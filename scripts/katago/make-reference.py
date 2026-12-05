#!/usr/bin/env python3
"""Writes shared/fixtures/katago-reference.json: positions with the outputs
KataGo's own binary gives for them, which the Swift engine (the encoder and
the Core ML networks) is checked against by scripts/check-katago-engine.sh.

The positions come from KataGo playing itself at several board sizes and
levels, sampled through each game and including the end, so they contain
ladders, passes and captures as real games do; plus one hand-made ko.

  python3 scripts/katago/make-reference.py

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


def rank_number(profile):
    """KataGo's inverse rank: 9d = 1 ... 1d = 9, 1k = 10 ... 20k = 29."""
    r = profile.replace('rank_', '')
    n = int(r[:-1])
    return 10 - n if r.endswith('d') else 9 + n


def move_json(color, v, size):
    p = parse_vertex(v, size)
    return {'c': color} if p is None else {'c': color, 'x': p[0], 'y': p[1]}


def snapshot(g, name, size, profile, moves):
    color = 'black' if len(moves) % 2 == 0 else 'white'
    g.setup(size, KOMI, profile, moves)
    legal = None
    row = {'name': name, 'size': size, 'komi': KOMI, 'rank': rank_number(profile), 'next': color,
           'moves': [move_json(c, v, size) for c, v in moves]}
    for key, human in (('main', False), ('human', True)):
        r = g.raw(human, color, '0')
        if legal is None:
            legal = [i for i, p in enumerate(r['policy']) if not is_nan(p)]
        row[key] = {'policy': {str(i): round(r['policy'][i], 6) for i in legal if r['policy'][i] >= 1e-6},
                    'pass': r['policyPass'], 'whiteWin': r['whiteWin']}
    row['legal'] = legal
    return row


def play_game(g, size, profile):
    g.setup(size, KOMI, profile, [])
    moves, passes = [], 0
    color = 'black'
    while passes < 2 and len(moves) < size * size * 3:
        v = g.cmd(f'genmove {color}')
        moves.append((color, v))
        passes = passes + 1 if v.lower() == 'pass' else 0
        color = 'white' if color == 'black' else 'black'
    return moves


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
    main()
