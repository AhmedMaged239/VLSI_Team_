import random, itertools
from loader_array_model import descriptors
def maxload_for(N, K, gap_fn):
    descs, _ = descriptors(N, K, gap_fn)
    worst = 0
    L = len(descs)
    for t in range(L + 8):
        cnt = [0]*4
        for r in range(8):
            ti = t - r
            d = descs[ti] if 0 <= ti < L else None
            if not d: continue
            if d['y'] + r < N and d['x'] < N and (d['x'] & 3) == 0:
                row = d['y'] + r
                cnt[((row & 3) + ((row >> 2) & 3)) & 3] += 1
        worst = max(worst, max(cnt))
    return worst
bad = []
rng = random.Random(7)
n = 0
for N in range(16, 65):
    for K in range(2, min(16, N) + 1):
        for g in list(range(0, 25)):
            n += 1
            if maxload_for(N, K, lambda g=g: g) > 2: bad.append((N, K, 'fixed gap', g))
        for _ in range(3):
            n += 1
            if maxload_for(N, K, lambda: rng.randrange(0, 60)) > 2: bad.append((N, K, 'random gaps'))
print("configs checked:", n, " violations:", len(bad)); print(bad[:10])
