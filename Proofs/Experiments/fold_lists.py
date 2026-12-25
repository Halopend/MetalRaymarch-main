"""Mirror lists of the polytope groups, exactly, in whole numbers and the golden ratio.
python3 fold_lists.py         the fewest passes each group needs, by trying every chamber
python3 fold_lists.py lean    the lists as Lean source, for Proofs/ThresholdProofs/FoldLists.lean"""
import itertools, sys

# a + b*phi, with phi^2 = phi + 1
class G(tuple):
    def __new__(c, a, b=0): return tuple.__new__(c, (a, b))
    def __add__(s, o): return G(s[0] + o[0], s[1] + o[1])
    def __sub__(s, o): return G(s[0] - o[0], s[1] - o[1])
    def __mul__(s, o): return G(s[0]*o[0] + s[1]*o[1], s[0]*o[1] + s[1]*o[0] + s[1]*o[1])
    def value(s): return s[0] + s[1] * 1.6180339887498949
N = lambda *v: tuple(x if isinstance(x, G) else G(x) for x in v)
dot = lambda u, v: sum((a * b for a, b in zip(u, v)), G(0))
neg = lambda v: tuple(G(0) - x for x in v)
phi, less = G(0, 1), G(-1, 1)   # phi and 1/phi

def even(p): return sum(p[i] > p[j] for i in range(len(p)) for j in range(i + 1, len(p))) % 2 == 0
def signs(v): return {tuple(x if s > 0 else G(0) - x for x, s in zip(v, k)) for k in itertools.product((1, -1), repeat=len(v))}
def perms(v, only_even=False): return {tuple(v[i] for i in p) for p in itertools.permutations(range(len(v))) if not only_even or even(p)}
def unit(d, i, k=1): return N(*[k if j == i else 0 for j in range(d)])
def closed(vectors): return set().union(*[signs(v) for v in vectors])

ALL = {
    "A3": closed(perms(N(1, 1, 0))),
    "B3": closed(perms(N(1, 1, 0)) | perms(N(1, 0, 0))),
    "H3": closed(perms(N(phi, 1, less), True) | perms(N(2, 0, 0))),
    "A4": {tuple(a - b for a, b in zip(unit(5, i), unit(5, j))) for i in range(5) for j in range(5) if i != j},
    "B4": closed(perms(N(1, 1, 0, 0)) | perms(N(1, 0, 0, 0))),
    "D4": closed(perms(N(1, 1, 0, 0))),
    "F4": closed(perms(N(2, 2, 0, 0)) | perms(N(2, 0, 0, 0)) | {N(1, 1, 1, 1)}),
    "H4": closed(perms(N(phi, 1, less, 0), True) | perms(N(2, 0, 0, 0)) | {N(1, 1, 1, 1)}),
    "B5": closed(perms(N(1, 1, 0, 0, 0)) | perms(N(1, 0, 0, 0, 0))),
}
NAME = {"A3": "tetrahedron", "B3": "cube", "H3": "icosahedron", "A4": "5-cell", "B4": "tesseract", "D4": "demitesseract", "F4": "24-cell", "H4": "120-cell", "B5": "5-cube"}

def positive_and_walls(roots):
    d = len(next(iter(roots))); centre = [97.0, 41.3, 17.9, 7.1, 2.3][:d]
    height = lambda v: sum(x.value() * c for x, c in zip(v, centre))
    pos = sorted((v for v in roots if height(v) > 0), key=height)
    # a wall is a mirror whose reflection sends no other positive root negative
    def reflect(b, s):   # |s|^2 b - 2 (b.s) s, a positive multiple of the mirror image
        n, k = dot(s, s), dot(b, s) + dot(b, s); return tuple(n * x - k * y for x, y in zip(b, s))
    return pos, [s for s in pos if all(b == s or height(reflect(b, s)) > 0 for b in pos)]

def main():
    for g, roots in ALL.items():
        pos, walls = positive_and_walls(roots)
        W = [[x.value() for x in v] for v in walls]
        reflect = lambda p, n: [a - 2 * sum(x * y for x, y in zip(p, n)) / sum(b * b for b in n) * b for a, b in zip(p, n)]
        # an interior point, then its orbit: one point in every chamber
        c = [0.0] * len(W[0])
        for _ in range(3000):
            for i, n in enumerate(W):
                k = (1 + 0.13 * i - sum(a * b for a, b in zip(c, n))) / sum(b * b for b in n); c = [a + k * b for a, b in zip(c, n)]
        key = lambda p: tuple(round(x, 5) + 0.0 for x in p)
        orbit, todo = {key(c): c}, [c]
        while todo:
            p = todo.pop()
            for n in W:
                q = reflect(p, n)
                if key(q) not in orbit: orbit[key(q)] = q; todo.append(q)
        def need(order):
            worst = 0
            for p in orbit.values():
                k = 0
                while any(sum(a * b for a, b in zip(p, n)) < -1e-7 for n in W):
                    for i in order:
                        if sum(a * b for a, b in zip(p, W[i])) < 0: p = reflect(p, W[i])
                    k += 1
                worst = max(worst, k)
            return worst
        orders = list(itertools.permutations(range(len(W)))) if len(orbit) <= 400 else [tuple(range(len(W)))]
        best = min(need(o) for o in orders)
        print(f"{g} {NAME[g]}: {len(walls)} walls, {len(pos)} mirrors, {len(orbit)} chambers, fewest passes {best}{'' if len(orders) > 1 else ' (one order tried)'}", flush=True)

def lean():
    vec = lambda v: "![" + ", ".join(f"⟨{x[0]}, {x[1]}⟩" for x in v) + "]"
    for g, roots in ALL.items():
        pos, walls = positive_and_walls(roots); d = len(pos[0])
        print(f"/-- The {NAME[g]} group {g}: {len(walls)} walls, {len(pos)} mirrors. -/")
        print(f"def group{g} : MirrorList {d} where\n  walls := [{', '.join(map(vec, walls))}]")
        rows = [", ".join(map(vec, pos[i:i + 3])) for i in range(0, len(pos), 3)]
        print("  roots := [" + ",\n    ".join(rows) + "]\n")
lean() if sys.argv[1:] == ["lean"] else main()
