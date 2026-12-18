#!/usr/bin/env python3
"""The review experiment: how well the phone's networks, with no search, judge
the moves of a finished game, against KataGo searching with a stronger network.

For every move of "mine" the phone's side (KataReview, through
ios-app/Tests/Review) says how many points it lost compared with the best of the
main network's favourites, which move that was, and how likely players of each
level were to choose it. KataGo's analysis engine gives the same positions a
real search. This sets the two side by side: whether the big mistakes are the
same ones, whether the better move shown is really better, and which rule for a
"good move" picks moves that search agrees are good.

Steps, each writing into DATA (a folder outside the repository, since it holds a
person's games, and not under /tmp, which a restart empties):

  review-experiment.py fetch DATA https://test.igo5.online maciek --rank 5k
      finished games of that player from a server's public API, a curated
      handful of each opponent; --all takes every one of them instead, for
      asking what varies between days rather than between networks
  review-experiment.py generate DATA --size 9 --games 5 --profile rank_20k
      games of the human network playing itself at that level ("mine" is Black)
  review-experiment.py search DATA [--visits 400]
      KataGo's analysis of every position of every game
  scripts/katago/review-experiment.sh DATA
      the phone's side (Core ML, on this Mac)
  review-experiment.py report DATA
      the comparison

Needs katago (KATAGO), the networks the app uses (see gtp.py) and, for the
search, KataGo's full network (KATAGO_SEARCH_MODEL, default the one Homebrew
ships).
"""
import argparse
import json
import math
import os
import statistics
import subprocess
import sys
import threading
import time
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gtp import KATAGO, Gtp, parse_vertex, vertex

SEARCH_MODEL = os.environ.get(
    'KATAGO_SEARCH_MODEL', '/opt/homebrew/share/katago/kata1-b18c384nbt-s9996604416-d4316597426.bin.gz')
ANALYSIS_CONFIG = os.environ.get('KATAGO_ANALYSIS_CONFIG', '/opt/homebrew/share/katago/configs/analysis_example.cfg')
RANKS = [29, 24, 19, 14, 10, 7, 3]  # KataReview.ranks: 20k 15k 10k 5k 1k 3d 7d


def rank_number(label):
    """'5k' -> 14, '1d' -> 9: KataGo's numbering, 9d = 1 ... 20k = 29."""
    n = int(label[:-1])
    return 10 - n if label.endswith('d') else 9 + n


def rank_label(n):
    return f'{n - 9}k' if n >= 10 else f'{10 - n}d'


def games_path(data):
    return os.path.join(data, 'games.json')


def load_games(data):
    path = games_path(data)
    return json.load(open(path)) if os.path.exists(path) else []


def save_games(data, games):
    os.makedirs(data, exist_ok=True)
    json.dump(games, open(games_path(data), 'w'), indent=1)


def add_games(data, new):
    games = load_games(data)
    known = {g['id'] for g in games}
    games += [g for g in new if g['id'] not in known]
    save_games(data, games)
    print(len(games), 'games in', games_path(data))


# --- fetch ------------------------------------------------------------------

def get_json(url):
    request = urllib.request.Request(url, headers={'User-Agent': 'igo5-review-experiment'})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def fetch(args):
    listing = get_json(f'{args.base}/api/games')
    mine = [g for g in listing if g['status'] == 'finished' and args.user in (g['blackUsername'], g['whiteUsername'])]
    mine.sort(key=lambda g: g['updatedAt'], reverse=True)

    def opponent(g):
        return g['whiteUsername'] if g['blackUsername'] == args.user else g['blackUsername']

    if args.all:
        chosen = mine
    else:
        chosen = [g for g in mine if g['size'] == 19 and opponent(g) == 'katago'][:args.katago]
        chosen += [g for g in mine if g['size'] == 19 and opponent(g) == 'gnugo'][:args.gnugo]
        chosen += [g for g in mine if g['size'] != 19]
    records = []
    for g in chosen:
        history = get_json(f"{args.base}/api/games/{g['id']}/history")
        moves = []
        for entry in history['moves']:
            if entry['eventType'] == 'MOVE':
                moves.append({'c': entry['color'], 'x': entry['point']['x'], 'y': entry['point']['y']})
            elif entry['eventType'] == 'PASS':
                moves.append({'c': entry['color']})
        both = g['blackUsername'] == g['whiteUsername']
        records.append({
            'id': g['id'], 'size': g['size'], 'komi': g['komi'], 'handicap': g['handicap'], 'moves': moves,
            'mine': 'both' if both else ('black' if g['blackUsername'] == args.user else 'white'),
            'reference': rank_number(args.rank),
            # The label carries the date for a person to read; these carry it,
            # and the two things most likely to move a mistake rate on their
            # own, for a program to join on.
            'createdAt': g['createdAt'],
            'opponent': opponent(g),
            'timeControl': g.get('timeControl'),
            'label': f"{time.strftime('%Y-%m-%d', time.localtime(g['createdAt'] / 1000))} vs {opponent(g)} {g['size']}x{g['size']}",
        })
        print(records[-1]['label'], len(moves), 'moves', flush=True)
    add_games(args.data, records)


# --- generate ---------------------------------------------------------------

def generate(args):
    g = Gtp()
    records = []
    for i in range(args.games):
        g.setup(args.size, args.komi, args.profile, [])
        moves, passes, color = [], 0, 'black'
        while passes < 2 and len(moves) < args.size * args.size * 3:
            v = g.cmd(f'genmove {color}')
            p = parse_vertex(v, args.size)
            moves.append({'c': color} if p is None else {'c': color, 'x': p[0], 'y': p[1]})
            passes = passes + 1 if p is None else 0
            color = 'white' if color == 'black' else 'black'
        level = args.profile.replace('rank_', '')
        records.append({
            'id': f'generated-{args.size}-{level}-{i}', 'size': args.size, 'komi': args.komi, 'handicap': 0,
            'moves': moves, 'mine': 'black', 'reference': rank_number(level),
            'label': f'KataGo {level} vs itself {args.size}x{args.size} #{i}',
        })
        print(records[-1]['label'], len(moves), 'moves', flush=True)
    g.close()
    add_games(args.data, records)


# --- search -----------------------------------------------------------------

def gtp_moves(game, moves):
    return [[m['c'][0].upper(), 'pass' if 'x' not in m else vertex(m['x'], m['y'], game['size'])] for m in moves]


def handicap_stones(game):
    """The app's placement (Rules.swift handicapPoints), which the server shares."""
    n, size = game['handicap'], game['size']
    if n < 2:
        return []
    low, mid, high = {9: (2, 4, 6), 13: (3, 6, 9), 19: (3, 9, 15)}[size]
    points = [(high, low), (low, high), (high, high), (low, low)][:min(n, 4)]
    if n >= 6:
        points += [(low, mid), (high, mid)]
    if n >= 8:
        points += [(mid, low), (mid, high)]
    if n in (5, 7, 9):
        points.append((mid, mid))
    return [['B', vertex(x, y, size)] for x, y in points]


def query(game, moves, turns, visits, qid):
    q = {'id': qid, 'moves': gtp_moves(game, moves), 'rules': 'japanese', 'komi': game['komi'],
         'boardXSize': game['size'], 'boardYSize': game['size'], 'analyzeTurns': turns, 'maxVisits': visits}
    stones = handicap_stones(game)
    if stones:
        q['initialStones'] = stones
        q['initialPlayer'] = 'W'
    return q


def load_answers(path):
    """The answers already in `path`, by query id and turn."""
    answers = {}
    if os.path.exists(path):
        for line in open(path):
            r = json.loads(line)
            answers.setdefault(r['id'], {})[r['turn']] = r['answer']
    return answers


def run_analysis(queries, path):
    """KataGo's answers, by query id and turn. Each is added to the JSON-lines
    file `path` as it comes, and turns already there are not asked again, so a
    run that is stopped loses nothing."""
    answers = load_answers(path)
    queries = [dict(q, analyzeTurns=[t for t in q['analyzeTurns'] if t not in answers.get(q['id'], {})])
               for q in queries]
    queries = [q for q in queries if q['analyzeTurns']]
    expected = sum(len(q['analyzeTurns']) for q in queries)
    if not expected:
        return answers
    # The example config keeps up to 2^23 evaluations, which over a few
    # thousand positions grew to 4 GB and took a 16 GB Mac down with it. With
    # 2^17 and one analysis thread KataGo stays flat near 2 GB and answers
    # about 24 positions a minute. A second thread was no faster and its
    # memory climbed without stopping: 4.3 GB after a minute, 5.8 GB after
    # two.
    process = subprocess.Popen(
        [KATAGO, 'analysis', '-model', SEARCH_MODEL, '-config', ANALYSIS_CONFIG,
         '-override-config', 'reportAnalysisWinratesAs=SIDETOMOVE,logToStderr=false,logDir=/tmp/katago-review-logs,'
         'nnCacheSizePowerOfTwo=17,numAnalysisThreads=1'],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)

    # Written from a thread of its own: KataGo answers while it reads, and
    # with nobody reading its answers both pipes fill and both sides wait.
    def write():
        for q in queries:
            process.stdin.write(json.dumps(q) + '\n')
        process.stdin.flush()
    threading.Thread(target=write, daemon=True).start()
    done = 0
    with open(path, 'a') as out:
        while done < expected:
            line = process.stdout.readline()
            if not line:
                raise RuntimeError('katago analysis stopped early')
            r = json.loads(line)
            if 'error' in r:
                raise RuntimeError(r)
            if 'warning' in r:
                continue
            answer = {
                'lead': r['rootInfo']['scoreLead'], 'visits': r['rootInfo']['visits'],
                'moves': {m['move']: (m['scoreLead'], m['visits']) for m in r['moveInfos']},
            }
            answers.setdefault(r['id'], {})[r['turnNumber']] = answer
            out.write(json.dumps({'id': r['id'], 'turn': r['turnNumber'], 'answer': answer}) + '\n')
            out.flush()
            done += 1
            if done % 200 == 0:
                print(done, 'of', expected, 'positions', flush=True)
    process.stdin.close()
    process.wait()
    return answers


def search(args):
    games = load_games(args.data)
    queries = [query(g, g['moves'], list(range(len(g['moves']) + 1)), args.visits, g['id']) for g in games]
    answers = run_analysis(queries, os.path.join(args.data, 'search.jsonl'))
    print('search.jsonl:', sum(len(a) for a in answers.values()), 'positions')


# --- report -----------------------------------------------------------------

def correlation(xs, ys):
    """Pearson's r. statistics.correlation would do, but it wants Python 3.10
    and the Mac this runs on has 3.9."""
    dx = [x - statistics.mean(xs) for x in xs]
    dy = [y - statistics.mean(ys) for y in ys]
    spread = math.sqrt(sum(d * d for d in dx) * sum(d * d for d in dy))
    return sum(a * b for a, b in zip(dx, dy)) / spread if spread else 0.0


def spearman(xs, ys):
    def ranks(v):
        order = sorted(range(len(v)), key=lambda i: v[i])
        r = [0.0] * len(v)
        for position, i in enumerate(order):
            r[i] = position
        return r
    return correlation(ranks(xs), ranks(ys))


def choice_vertex(choice, size):
    return 'pass' if choice.get('pass') else vertex(choice['x'], choice['y'], size)


def report(args):
    games = {g['id']: g for g in load_games(args.data)}
    answers = load_answers(os.path.join(args.data, 'search.jsonl'))
    rows = [json.loads(line) for line in open(os.path.join(args.data, 'raw.jsonl'))]

    # The search's word on each move of mine: points lost against its best,
    # from the side to move before and after.
    for r in rows:
        a = answers[r['game']]
        t = r['turn']
        r['search'] = None
        if t in a and t + 1 in a:
            r['search'] = a[t]['lead'] + a[t + 1]['lead']
    rows = [r for r in rows if r['search'] is not None]

    # The better move the phone would show: what search makes of it. From the
    # search of the position when it explored it enough, otherwise asked for.
    missing = []
    for r in rows:
        game = games[r['game']]
        r['bestVertex'] = choice_vertex(r['best'], game['size'])
        r['playedVertex'] = choice_vertex(r['played'], game['size'])
        r['suggestion'] = None
        if r['bestVertex'] == r['playedVertex']:
            continue
        seen = answers[r['game']][r['turn']]['moves'].get(r['bestVertex'])
        if seen and seen[1] >= 20:
            r['suggestion'] = answers[r['game']][r['turn']]['lead'] - seen[0]
        else:
            move = {'c': r['c']} if r['best'].get('pass') else {'c': r['c'], 'x': r['best']['x'], 'y': r['best']['y']}
            qid = f"{r['game']}#{r['turn']}"
            missing.append((r, query(game, game['moves'][:r['turn']] + [move], [r['turn'] + 1], args.visits, qid)))
    if missing:
        print('asking KataGo about', len(missing), 'suggested moves it had not explored', flush=True)
        extra = run_analysis([q for _, q in missing], os.path.join(args.data, 'suggestions.jsonl'))
        for r, q in missing:
            after = extra[q['id']][r['turn'] + 1]['lead']
            r['suggestion'] = answers[r['game']][r['turn']]['lead'] + after

    def section(title, subset, thresholds, flag):
        if not subset:
            return
        print(f'\n=== {title}: {len(subset)} moves in {len({r["game"] for r in subset})} games ===')
        s = [r['search'] for r in subset]
        one = [r['pointsLost'] for r in subset]
        ba = [r['leadBefore'] - r['leadAfter'] for r in subset]
        print(f'points lost, phone vs search: correlation {correlation(one, s):.2f} (rank {spearman(one, s):.2f}); '
              f'before/after only: {correlation(ba, s):.2f} (rank {spearman(ba, s):.2f})')
        print(f'mean |difference| {statistics.mean(abs(a - b) for a, b in zip(one, s)):.2f} points; '
              f'search median loss {statistics.median(s):.2f}')
        print('mistakes  (threshold: search says / phone says / both / precision / recall)')
        for t in thresholds:
            real = [r for r in subset if r['search'] >= t]
            said = [r for r in subset if r['pointsLost'] >= t]
            both = [r for r in said if r['search'] >= t]
            close = [r for r in said if r['search'] >= t / 2]
            print(f'  >= {t:>4}: {len(real):4} / {len(said):4} / {len(both):4} / '
                  f'{len(both) / max(len(said), 1):5.0%} (half-way {len(close) / max(len(said), 1):4.0%}) / {len(both) / max(len(real), 1):5.0%}')
        # The three biggest per game, as the summary would list them.
        overlap, top1, counted = 0, 0, 0
        for game_id in {r['game'] for r in subset}:
            mine = [r for r in subset if r['game'] == game_id]
            if len(mine) < 6:
                continue
            by_search = {r['turn'] for r in sorted(mine, key=lambda r: -r['search'])[:3]}
            by_phone = sorted(mine, key=lambda r: -r['pointsLost'])[:3]
            overlap += len(by_search & {r['turn'] for r in by_phone})
            top1 += by_phone[0]['turn'] in by_search
            counted += 1
        print(f'three biggest per game: {overlap / max(counted, 1):.1f} of 3 the same as search\'s; '
              f'the phone\'s biggest is among search\'s three in {top1} of {counted} games')
        flagged = [r for r in subset if r['pointsLost'] >= flag and r['suggestion'] is not None]
        if flagged:
            better = [r for r in flagged if r['suggestion'] <= r['search'] - max(0.5, r['search'] / 2)]
            good = [r for r in flagged if r['suggestion'] <= 1.0]
            print(f'better move shown for {len(flagged)} moves losing >= {flag}: search agrees it saves at least half '
                  f'in {len(better) / len(flagged):.0%}, and it is within a point of search\'s best in {len(good) / len(flagged):.0%}')
        base = sum(r['search'] <= 0.5 for r in subset) / len(subset)
        print(f'good moves  (any move of mine is within half a point of best by search: {base:.0%})')
        for name, rule in GOOD_RULES:
            picked = [r for r in subset if rule(r)]
            if not picked:
                print(f'  {name}: none')
                continue
            fine = sum(r['search'] <= 0.5 for r in picked) / len(picked)
            ok = sum(r['search'] <= 1.0 for r in picked) / len(picked)
            per_game = len(picked) / len({r['game'] for r in subset})
            print(f'  {name}: {len(picked)} moves, {per_game:.1f} a game; search: within 0.5 {fine:.0%}, within 1 {ok:.0%}')
        if args.examples:
            for name, rule in GOOD_RULES[:1]:
                for r in [r for r in subset if rule(r)][:args.examples]:
                    print('   e.g.', describe(r, games))
            for r in sorted(subset, key=lambda r: -r['pointsLost'])[:args.examples]:
                print('   big:', describe(r, games))

    for size, thresholds, flag in ((19, [2, 3, 5, 8, 12], 3), (9, [1, 2, 3, 5, 8], 2)):
        for source in ('real', 'generated'):
            subset = [r for r in rows if games[r['game']]['size'] == size
                      and games[r['game']]['id'].startswith('generated') == (source == 'generated')]
            section(f'{size}x{size} {source}', subset, thresholds, flag)


def strongest(r, reference):
    return max((p for k, p in r['human'].items() if int(k) < reference), default=0.0)


GAMES_FOR_RULES = {}


def rule_factory(max_lost, max_ref, factor, need_top=False):
    def rule(r):
        game = GAMES_FOR_RULES[r['game']]
        reference = min(RANKS, key=lambda k: abs(k - game['reference']))
        p_ref = r['human'][str(reference)]
        p_strong = strongest(r, reference)
        if r['pointsLost'] > max_lost or p_ref > max_ref or p_strong < factor * p_ref:
            return False
        return not need_top or r['bestVertex'] == r['playedVertex']
    return rule


GOOD_RULES = [
    ('lost <= 0.5, at my level <= 20%, stronger players x2', rule_factory(0.5, 0.20, 2)),
    ('lost <= 0.5, at my level <= 10%, stronger players x3', rule_factory(0.5, 0.10, 3)),
    ('lost <= 0.3, the network\'s best, at my level <= 30%', rule_factory(0.3, 0.30, 0, need_top=True)),
    ('lost <= 0.3, the network\'s best, at my level <= 30%, stronger x1.5', rule_factory(0.3, 0.30, 1.5, need_top=True)),
]


def describe(r, games):
    game = games[r['game']]
    reference = min(RANKS, key=lambda k: abs(k - game['reference']))
    human = ' '.join(f"{rank_label(int(k))} {p:.0%}" for k, p in sorted(r['human'].items(), key=lambda kv: -int(kv[0])))
    return (f"{game['label']} move {r['turn'] + 1} {r['playedVertex']}: phone lost {r['pointsLost']:.1f}, search {r['search']:.1f}; "
            f"better {r['bestVertex']} (search loss {r['suggestion'] if r['suggestion'] is None else round(r['suggestion'], 1)}); "
            f"chosen by {human} (mine {rank_label(reference)})")


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest='step', required=True)
    p = sub.add_parser('fetch')
    p.add_argument('data'), p.add_argument('base'), p.add_argument('user')
    p.add_argument('--rank', default='5k'), p.add_argument('--katago', type=int, default=10)
    p.add_argument('--gnugo', type=int, default=8), p.add_argument('--all', action='store_true')
    p = sub.add_parser('generate')
    p.add_argument('data'), p.add_argument('--size', type=int, default=9), p.add_argument('--games', type=int, default=5)
    p.add_argument('--profile', default='rank_20k'), p.add_argument('--komi', type=float, default=6.5)
    p = sub.add_parser('search')
    p.add_argument('data'), p.add_argument('--visits', type=int, default=400)
    p = sub.add_parser('report')
    p.add_argument('data'), p.add_argument('--visits', type=int, default=400), p.add_argument('--examples', type=int, default=0)
    args = parser.parse_args()
    if args.step == 'report':
        GAMES_FOR_RULES.update({g['id']: g for g in load_games(args.data)})
    {'fetch': fetch, 'generate': generate, 'search': search, 'report': report}[args.step](args)


if __name__ == '__main__':
    main()
