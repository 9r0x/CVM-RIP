#!/usr/bin/env python3
import math
import random
import statistics
import sys

TRIALS = 30


def draws_to_collision(bits):
    seen, n = set(), 0
    while True:
        n += 1
        v = random.getrandbits(bits)
        if v in seen:
            return n
        seen.add(v)


def main():
    print("d2: draws to the first collision, mean of %d simulations, and the theory" % TRIALS)
    for bits in (20, 24, 32, 36):
        mean = statistics.fmean(draws_to_collision(bits) for _ in range(TRIALS))
        theory = math.sqrt(math.pi / 2) * 2 ** (bits / 2)
        print("d2: %2d bits  %8.0f  %8.0f" % (bits, mean, theory))
    return True


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
