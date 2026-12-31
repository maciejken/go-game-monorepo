#!/usr/bin/env python3
"""Adds what KataGo's main network says beyond its policy to every position of
shared/fixtures/katago-reference.json: its ownership map and its score lead
(one symmetry, from White's side, as KataGo prints them), so the on-device
network's can be checked against the real thing the way its policy is. The
positions themselves are left exactly as they are.

  python3 scripts/katago/add-main-outputs.py

Needs katago and the two networks (see gtp.py).
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gtp import Gtp, vertex

FIXTURE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'shared', 'fixtures', 'katago-reference.json')


def main():
    data = json.load(open(FIXTURE))
    g = Gtp()
    for i, position in enumerate(data['positions']):
        size = position['size']
        moves = [(m['c'], 'pass' if 'x' not in m else vertex(m['x'], m['y'], size)) for m in position['moves']]
        stones = [(s['x'], s['y']) for s in position.get('handicap', [])]
        # The main network does not look at the rank; any profile will do.
        g.setup(size, position['komi'], 'rank_5k', moves, stones)
        raw = g.raw(False, position['next'], '0')
        position['main']['whiteOwnership'] = [round(v, 4) for v in raw['whiteOwnership']]
        position['main']['whiteLead'] = raw['whiteLead']
        if (i + 1) % 20 == 0:
            print(i + 1, 'of', len(data['positions']), flush=True)
    g.close()
    json.dump(data, open(FIXTURE, 'w'), separators=(',', ':'))
    print(len(data['positions']), 'positions now carry KataGo\'s ownership and score lead')


if __name__ == '__main__':
    main()
