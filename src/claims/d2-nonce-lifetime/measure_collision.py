#!/usr/bin/env python3
"""Reproduce the aes-gcm-random (D2) numbers on any host (stdlib only, no root).

Prints: machine spec; forced IV-generation rate via os.urandom(12) at 1/4/16
cores (mean +/- 95% CI over --reps runs); and writes-to-first-collision for b
in {20,24,32,36} (mean +/- std over many trials) vs the birthday mean
1.25*2^(b/2). Run inside the guest for representative rates; paste the emitted
JSON back for the table.

  python3 measure_collision.py [--trials-scale S] [--rate-seconds T]
                               [--reps R] [--cores 1 4 16] [--json out.json]
"""
import os, time, math, json, random, platform, statistics, argparse
import multiprocessing as mp

_T95 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 6: 2.447, 7: 2.365,
        8: 2.306, 9: 2.262, 10: 2.228, 11: 2.201, 12: 2.179, 13: 2.160,
        14: 2.145, 15: 2.131, 16: 2.120, 17: 2.110, 18: 2.101, 19: 2.093,
        20: 2.086, 21: 2.080, 22: 2.074, 23: 2.069, 24: 2.064, 25: 2.060,
        26: 2.056, 27: 2.052, 28: 2.048, 29: 2.045, 30: 2.042}


def t95(dof):
    if dof <= 0:
        return 0.0
    return _T95[dof] if dof <= 30 else 1.96


def theory(b):
    return math.sqrt(math.pi / 2) * 2 ** (b / 2)


def _field(path, key):
    try:
        with open(path) as f:
            for line in f:
                if line.lower().startswith(key):
                    return line.split(":", 1)[1].strip()
    except OSError:
        return None


def machine_spec():
    mem = _field("/proc/meminfo", "memtotal")
    flags = []
    try:
        txt = open("/proc/cpuinfo").read().lower()
        flags = [t for t in ("sev_snp", "sev_es", "sev", "tdx_guest", "tdx") if t in txt]
    except OSError:
        pass
    return {
        "cpu": _field("/proc/cpuinfo", "model name") or platform.processor() or "unknown",
        "logical_cores": os.cpu_count(),
        "mem_gib": round(int(mem.split()[0]) / (1024 * 1024), 1) if mem else None,
        "kernel": platform.release(),
        "platform": platform.platform(),
        "python": platform.python_version(),
        "cvm_flags": flags or ["none-detected"],
    }


def _burst(seconds):
    """os.urandom(12) calls per second over a wall-clock window."""
    n, end = 0, time.perf_counter() + seconds
    while time.perf_counter() < end:
        for _ in range(4096):
            os.urandom(12)
        n += 4096
    return n / seconds


def rate_at(cores, seconds, reps):
    vals = []
    for _ in range(reps):
        if cores == 1:
            vals.append(_burst(seconds))
        else:
            with mp.Pool(cores) as pool:
                vals.append(sum(pool.map(_burst, [seconds] * cores)))
    m = statistics.fmean(vals)
    sd = statistics.stdev(vals) if reps > 1 else 0.0
    ci = t95(reps - 1) * sd / math.sqrt(reps) if reps > 1 else 0.0
    return m, sd, ci


def one_collision(b, rnd):
    seen, c = set(), 0
    while True:
        v = rnd(b)
        c += 1
        if v in seen:
            return c
        seen.add(v)


def birthday(bits, scale):
    base = {20: 3000, 24: 1500, 32: 300, 36: 100}
    rnd, out = random.getrandbits, {}
    for b in bits:
        T = max(20, int(base.get(b, 200) * scale))
        s = [one_collision(b, rnd) for _ in range(T)]
        out[b] = {"trials": T, "mean": statistics.fmean(s),
                  "std": statistics.pstdev(s) if T > 1 else 0.0,
                  "theory": theory(b), "ratio": statistics.fmean(s) / theory(b)}
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--trials-scale", type=float, default=1.0)
    ap.add_argument("--rate-seconds", type=float, default=2.0)
    ap.add_argument("--reps", type=int, default=30)
    ap.add_argument("--cores", type=int, nargs="+", default=[1, 4, 16])
    ap.add_argument("--bits", type=int, nargs="+", default=[20, 24, 32, 36])
    ap.add_argument("--json", type=str, default=None)
    a = ap.parse_args()
    DAY = 86400

    spec = machine_spec()
    print("== machine spec ==")
    for k, v in spec.items():
        print(f"  {k:14s}: {v}")

    print(f"\n== (2) forced IV-generation rate (os.urandom(12), writes/s, "
          f"mean +/- 95% CI over {a.reps} reps) ==")
    rates = {}
    for c in a.cores:
        m, sd, ci = rate_at(c, a.rate_seconds, a.reps)
        eta_d = theory(96) / m / DAY
        rates[c] = {"mean": m, "std": sd, "ci95": ci, "reps": a.reps}
        print(f"  {c:2d} core(s): {m:15,.0f} +/- {ci:>11,.0f} (95% CI)   "
              f"96-bit collision ETA {eta_d:,.1f} d ({eta_d/365.25:,.2f} yr)")

    print("\n== (3) birthday validation: writes to first b-bit collision ==")
    bd = birthday(a.bits, a.trials_scale)
    print(f"  {'b':>3} {'trials':>7} {'measured mean':>15} {'std':>12} "
          f"{'theory 1.25*2^(b/2)':>20} {'ratio':>6}")
    for b in a.bits:
        r = bd[b]
        print(f"  {b:>3} {r['trials']:>7} {r['mean']:>15,.0f} {r['std']:>12,.0f} "
              f"{r['theory']:>20,.0f} {r['ratio']:>6.2f}")

    result = {"machine": spec,
              "iv_rate": {str(c): rates[c] for c in a.cores},
              "birthday": {str(b): bd[b] for b in a.bits}}
    print("\n== JSON (paste this back) ==")
    print(json.dumps(result, indent=2))
    if a.json:
        json.dump(result, open(a.json, "w"), indent=2)
        print(f"\nwrote {a.json}")


if __name__ == "__main__":
    main()
