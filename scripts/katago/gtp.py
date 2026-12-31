"""A tiny GTP client for KataGo: one process, commands in, text out.

Used to produce the reference data the Swift engine is checked against
(make-reference.py). It talks to the same KataGo binary and networks the
katago-service uses, and to its config (katago-service/gtp.cfg).

Paths come from the environment, defaulting to where katago-service keeps them:
  KATAGO        the katago executable
  KATAGO_MAIN   the main network (.bin.gz)
  KATAGO_HUMAN  the human-SL network (.bin.gz)
"""
import math
import os
import shutil
import subprocess

HOME = os.path.expanduser('~')
HERE = os.path.dirname(os.path.abspath(__file__))
KATAGO = os.environ.get('KATAGO') or shutil.which('katago') or '/opt/homebrew/bin/katago'
MAIN = os.environ.get('KATAGO_MAIN', f'{HOME}/.katago/human-sl/b10c384h6nbttflrs.bin.gz')
HUMAN = os.environ.get('KATAGO_HUMAN', f'{HOME}/.katago/human-sl/b18c384nbt-humanv0.bin.gz')
CONFIG = os.path.join(HERE, '..', '..', 'katago-service', 'gtp.cfg')

LETTERS = 'ABCDEFGHJKLMNOPQRST'


def vertex(x, y, size):
    """(0, 0) is the top-left point like the app's board; GTP counts from the bottom-left."""
    return f'{LETTERS[x]}{size - y}'


def parse_vertex(v, size):
    if v.lower() == 'pass':
        return None
    return LETTERS.index(v[0].upper()), size - int(v[1:])


class Gtp:
    _n = 0

    def __init__(self):
        self.p = subprocess.Popen(
            [KATAGO, 'gtp', '-model', MAIN, '-human-model', HUMAN, '-config', CONFIG],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1,
        )
        self.cmd('boardsize 19')
        self.cmd('genmove black')  # the first move compiles the backend

    def cmd(self, line):
        # The network commands print blank lines inside their answer, so a
        # blank line cannot mark the end. A second, trivial command with its
        # own id does: its answer is the first line that starts "=<id>".
        Gtp._n += 1
        sentinel = f'{900000 + Gtp._n}'
        self.p.stdin.write(f'{line}\n{sentinel} protocol_version\n')
        self.p.stdin.flush()
        out = []
        while True:
            row = self.p.stdout.readline()
            if row == '':
                raise RuntimeError(f'katago exited during: {line}')
            if row.startswith(f'={sentinel}') or row.startswith(f'?{sentinel}'):
                break
            out.append(row.rstrip('\n'))
        text = '\n'.join(out).strip()
        if text.startswith('?'):
            raise RuntimeError(f'{line} -> {text}')
        return text[1:].strip()

    def setup(self, size, komi, profile, moves, handicap=()):
        """moves: [(color, 'D4' | 'pass')]; handicap: [(x, y)] stones for Black, after which White plays"""
        self.cmd(f'boardsize {size}')
        self.cmd('clear_board')
        self.cmd(f'komi {komi}')
        if handicap:
            self.cmd('set_free_handicap ' + ' '.join(vertex(x, y, size) for x, y in handicap))
        self.cmd(f'kata-set-param humanSLProfile {profile}')
        for color, v in moves:
            self.cmd(f'play {color} {v}')

    def raw(self, human, color, symmetry='0'):
        """The network's raw answer for one symmetry: a dict of floats and lists (NaN where a move is illegal)."""
        text = self.cmd(f"kata-raw-{'human-' if human else ''}nn {color} {symmetry}")
        tokens = text.split()
        result, i = {}, 0
        while i < len(tokens):
            if tokens[i] == 'symmetry':
                i += 2
                continue
            key, j, vals = tokens[i], i + 1, []
            while j < len(tokens) and _is_float(tokens[j]):
                vals.append(float(tokens[j]))
                j += 1
            result[key] = vals if len(vals) > 1 else (vals[0] if vals else None)
            i = j
        return result

    def close(self):
        try:
            self.cmd('quit')
        except Exception:
            pass
        self.p.kill()


def _is_float(s):
    try:
        float(s)
        return True
    except ValueError:
        return s.lower() == 'nan'


def is_nan(x):
    return isinstance(x, float) and math.isnan(x)
