#!/usr/bin/env python3
"""Writes shared/fixtures/katago-reference.json: positions with the outputs
KataGo's own binary gives for them, which the Swift engine (the encoder and
the Core ML networks) is checked against by scripts/check-katago-engine.sh.

The positions come from KataGo playing itself at several board sizes and
levels, sampled through each game and including the end, so they contain
ladders, passes and captures as real games do; plus one hand-made ko.

  python3 scripts/katago/make-reference.py            everything, from scratch
  python3 scripts/katago/make-reference.py handicap   only the handicap games,
                                                      replacing those in the file

Needs katago and the two networks (see gtp.py). Takes a few minutes.
"""
import json
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gtp import Gtp, is_nan, parse_vertex

KOMI = 6.5
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'shared', 'fixtures', 'katago-reference.json')
# (board size, level, positions are taken every this many moves)
GAMES = [(19, 'rank_20k', 12), (19, 'rank_5k', 12), (19, 'rank_9d', 12), (13, 'rank_5k', 9), (9, 'rank_1d', 6), (9, 'rank_15k', 6)]


# (board size, level, every this many moves, handicap stones, komi). The same
# placement as the app's (Rules.swift handicapPoints), which the Swift check
# compares; White moves first.
HANDICAP_GAMES = [
    (19, 'rank_20k', 12, 9, 0.5), (19, 'rank_5k', 12, 4, 0.5), (19, 'rank_1d', 12, 6, 0.5),
    (19, 'rank_15k', 12, 2, 0.0), (13, 'rank_10k', 9, 5, 0.5), (13, 'rank_5k', 9, 3, 0.0),
    (9, 'rank_15k', 6, 2, 0.5), (9, 'rank_5k', 6, 5, 0.5),
]
STARS = {9: (2, 4, 6), 13: (3, 6, 9), 19: (3, 9, 15)}


def handicap_points(size, n):
    low, mid, high = STARS[size]
    points = [(high, low), (low, high), (high, high), (low, low)][:min(n, 4)]
    if n >= 6:
        points += [(low, mid), (high, mid)]
    if n >= 8:
        points += [(mid, low), (mid, high)]
    if n in (5, 7, 9):
        points.append((mid, mid))
    return points


def rank_number(profile):
    """KataGo's inverse rank: 9d = 1 ... 1d = 9, 1k = 10 ... 20k = 29."""
    r = profile.replace('rank_', '')
    n = int(r[:-1])
    return 10 - n if r.endswith('d') else 9 + n


def move_json(color, v, size):
    p = parse_vertex(v, size)
    return {'c': color} if p is None else {'c': color, 'x': p[0], 'y': p[1]}


def snapshot(g, name, size, profile, moves, handicap=(), komi=KOMI):
    first, second = ('white', 'black') if handicap else ('black', 'white')
    color = first if len(moves) % 2 == 0 else second
    g.setup(size, komi, profile, moves, handicap)
    legal = None
    row = {'name': name, 'size': size, 'komi': komi, 'rank': rank_number(profile), 'next': color,
           'moves': [move_json(c, v, size) for c, v in moves]}
    if handicap:
        row['handicap'] = [{'x': x, 'y': y} for x, y in handicap]
    for key, human in (('main', False), ('human', True)):
        r = g.raw(human, color, '0')
        if legal is None:
            legal = [i for i, p in enumerate(r['policy']) if not is_nan(p)]
        row[key] = {'policy': {str(i): round(r['policy'][i], 6) for i in legal if r['policy'][i] >= 1e-6},
                    'pass': r['policyPass'], 'whiteWin': r['whiteWin']}
    row['legal'] = legal
    return row


def play_game(g, size, profile, handicap=(), komi=KOMI):
    g.setup(size, komi, profile, [], handicap)
    moves, passes = [], 0
    color = 'white' if handicap else 'black'
    while passes < 2 and len(moves) < size * size * 3:
        v = g.cmd(f'genmove {color}')
        moves.append((color, v))
        passes = passes + 1 if v.lower() == 'pass' else 0
        color = 'white' if color == 'black' else 'black'
    return moves


def main_handicap():
    g = Gtp()
    kept = json.load(open(OUT))
    positions = [p for p in kept['positions'] if 'handicap' not in p]
    for size, profile, step, n, komi in HANDICAP_GAMES:
        stones = handicap_points(size, n)
        moves = play_game(g, size, profile, stones, komi)
        ks = sorted(set(range(0, len(moves), step)) | {len(moves) - 2, len(moves) - 1})
        for k in ks:
            positions.append(snapshot(g, f'{size}x{size} {profile} handicap {n} komi {komi} move {k}', size, profile, moves[:k], stones, komi))
        print(size, profile, 'handicap', n, len(moves), 'moves,', len(positions), 'positions so far', flush=True)
    g.close()
    json.dump({'version': 1, 'komi': KOMI, 'positions': positions}, open(OUT, 'w'), separators=(',', ':'))
    print(len(positions), 'positions written to', os.path.normpath(OUT))


def main():
    g = Gtp()
    positions = []
    for size, profile, step in GAMES:
        moves = play_game(g, size, profile)
        ks = sorted(set(range(0, len(moves), step)) | {len(moves) - 2, len(moves) - 1})
        for k in ks:
            positions.append(snapshot(g, f'{size}x{size} {profile} move {k}', size, profile, moves[:k]))
        print(size, profile, len(moves), 'moves,', len(positions), 'positions so far', flush=True)

    # A ko: black takes the stone at B2 with C2, leaving white unable to retake at once.
    ko = [('black', 'B9'), ('white', 'B8'), ('black', 'A8'), ('white', 'C9'), ('black', 'B7'),
          ('white', 'D8'), ('black', 'pass'), ('white', 'C7'), ('black', 'C8')]
    positions.append(snapshot(g, '9x9 ko', 9, 'rank_5k', ko))
    g.close()

    json.dump({'version': 1, 'komi': KOMI, 'positions': positions}, open(OUT, 'w'), separators=(',', ':'))
    print(len(positions), 'positions written to', os.path.normpath(OUT))


if __name__ == '__main__':
    main_handicap() if sys.argv[1:] == ['handicap'] else main()
