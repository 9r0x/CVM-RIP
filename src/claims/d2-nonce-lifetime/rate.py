#!/usr/bin/env python3
import json
import math
import os
import shutil
import statistics
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import lab

HERE = os.path.dirname(os.path.abspath(__file__))
RATE = "/sys/kernel/debug/ivbench/rate"
REPS = int(os.environ.get("REPS", "30"))
T95 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 9: 2.262, 14: 2.145, 29: 2.045}
DAY = 86400


def human_time(seconds):
    year = 365.25 * DAY
    return "%.1f yr" % (seconds / year) if seconds >= year else "%.0f d" % (seconds / DAY)


def measure(cpus):
    procs = [subprocess.Popen(["sudo", "taskset", "-c", str(c), "cat", RATE], stdout=subprocess.PIPE, text=True)
             for c in cpus]
    return sum(int(p.communicate()[0]) for p in procs)


def build_module(build):
    if os.access(build, os.R_OK | os.X_OK):
        subprocess.run(["make", "-C", build, "M=" + HERE], check=True, capture_output=True)
        return os.path.join(HERE, "ivbench.ko")
    scratch = tempfile.mkdtemp(prefix="rip-ivbench-")
    for name in ("ivbench.c", "Makefile"):
        shutil.copy(os.path.join(HERE, name), scratch)
    lab.sudo("make", "-C", build, "M=" + scratch, capture_output=True)
    return os.path.join(scratch, "ivbench.ko")


def main():
    build = "/lib/modules/%s/build" % os.uname().release
    if not os.path.isdir(build) and lab.sudo("test", "-d", build, check=False).returncode != 0:
        sys.exit("no kernel headers at %s (apt install linux-headers-$(uname -r))" % build)
    module = build_module(build)
    lab.sudo("rmmod", "ivbench", check=False, capture_output=True)
    loaded = lab.sudo("insmod", module, check=False, capture_output=True)
    if loaded.returncode != 0:
        sys.exit("cannot load ivbench.ko: %s" % loaded.stderr.decode(errors="replace").strip())
    table = {}
    try:
        print("d2: get_random_bytes(12) calls per second, mean of %d runs with 95%% CI; time to a 96-bit collision"
              % REPS)
        for cores in (c for c in (1, 4, 16) if c <= os.cpu_count()):
            vals = [measure(range(cores)) for _ in range(REPS)]
            mean = statistics.fmean(vals)
            ci = T95.get(REPS - 1, 2.0) * statistics.stdev(vals) / math.sqrt(REPS)
            collision = math.sqrt(math.pi / 2) * 2 ** 48 / mean
            table[cores] = dict(mean=mean, ci95=ci, reps=REPS)
            print("d2: %3d %s %7.2fM +/- %6.2fM %9s"
                  % (cores, "core " if cores == 1 else "cores", mean / 1e6, ci / 1e6, human_time(collision)))
    finally:
        lab.sudo("rmmod", "ivbench", check=False, capture_output=True)
    if len(sys.argv) > 1:
        json.dump(table, open(sys.argv[1], "w"), indent=1)
    return True


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
