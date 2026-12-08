#!/usr/bin/env python3
import json
import math
import os
import sys
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.ticker import LogLocator

MID = "#00233D"
RISK = "#A33A31"
GRID = "#E6E6E6"
RULE = "#C7C7C7"
REF = "#666666"
NIST = 2 ** 32
HOUR, DAY, YEAR = 3600, 86400, 365.25 * 86400
PAPER_RATES = {1: 9_029_086, 4: 34_392_337, 16: 136_191_863}
LINE_STYLES = ((0, (1, 2)), (0, (5, 2)), "-")
OUTDIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "figures")
plt.rcParams.update({
    "font.family": "sans-serif",
    "font.size": 9,
    "axes.labelsize": 9,
    "axes.labelcolor": MID,
    "xtick.labelsize": 8,
    "ytick.labelsize": 8,
})


def expected_draws(bits):
    return math.sqrt(math.pi / 2) * 2 ** (bits / 2)


def style(ax):
    for spine in ("top", "right"):
        ax.spines[spine].set_visible(False)
    for spine in ("left", "bottom"):
        ax.spines[spine].set_color(REF)
    ax.tick_params(colors=REF)


def human(seconds):
    if seconds < 60:
        return f"{seconds:.2g} s"
    if seconds < HOUR:
        return f"{seconds / 60:.0f} min"
    if seconds < DAY:
        return f"{seconds / HOUR:.0f} h"
    if seconds < YEAR:
        return f"{seconds / DAY:.0f} d"
    return f"{seconds / YEAR:.1f} yr"


def load_rates():
    if len(sys.argv) > 1:
        with open(sys.argv[1]) as f:
            return {int(cores): r["mean"] for cores, r in json.load(f).items()}
    return PAPER_RATES


def collision_time_figure(rates):
    top_rate = max(rates.values())
    cores = [(rates[c], "%d core%s" % (c, "" if c == 1 else "s"), ls)
             for c, ls in zip(sorted(rates), LINE_STYLES)]
    box = dict(boxstyle="round,pad=0.15", fc="white", ec="none", alpha=0.9)

    fig, ax = plt.subplots(figsize=(6.4, 3.2))
    R = np.logspace(6, max(np.log10(2e8), np.log10(top_rate * 1.5)), 500)
    ax.plot(R, expected_draws(96) / R, color=MID, lw=2.4, label="full 96-bit IV", zorder=2)
    ax.plot(R, NIST / R, color=RISK, lw=1.8, ls=(0, (6, 3)), zorder=2, label=r"NIST $2^{32}$ cap")
    for y, text in ((HOUR, "1 hour"), (DAY, "1 day"), (YEAR, "1 year"), (10 * YEAR, "10 years")):
        ax.axhline(y, color=RULE, lw=0.8, ls="--", zorder=0)
        ax.text(R[-1], y, "  " + text, va="center", ha="left", fontsize=7.5, color=REF)
    for rate, label, ls in cores:
        ax.axvline(rate, color=MID, lw=1.4, ls=ls, zorder=3)
        ax.text(rate * 1.06, 4e-2, label, rotation=90, va="bottom", ha="left", fontsize=8, color=MID,
                fontweight="bold", bbox=box)
    last = len(cores) - 1
    for n, (rate, label, ls) in enumerate(cores):
        dx, dy, ha = (-5, -15, "right") if n == last else (4, 12, "left")
        ax.plot([rate], [expected_draws(96) / rate], "o", color=MID, ms=5, zorder=6)
        ax.annotate(human(expected_draws(96) / rate), (rate, expected_draws(96) / rate), xytext=(dx, dy),
                    textcoords="offset points", fontsize=8, color=MID, fontweight="bold", ha=ha, zorder=7, bbox=box)
    ax.set_xscale("log")
    ax.set_yscale("log")
    ax.set_xlabel("Forced IV generation rate (writes/s)")
    ax.set_ylabel("Expected time (s)")
    ax.set_xlim(R[0], R[-1])
    ax.set_ylim(1e-2, 1e10)
    ax.xaxis.set_major_locator(LogLocator(base=10, numticks=8))
    ax.grid(True, which="major", color=GRID, lw=0.6, zorder=0)
    ax.legend(frameon=False, fontsize=8, loc="lower left", labelcolor="linecolor")
    style(ax)
    fig.tight_layout()
    fig.savefig(os.path.join(OUTDIR, "colltime_rate.pdf"), bbox_inches="tight", pad_inches=0.02)


def entropy_figure(top_rate):
    fig, ax = plt.subplots(figsize=(6.4, 2.55))
    bits = np.linspace(20, 96, 400)
    ax.plot(bits, expected_draws(bits) / top_rate, color=MID, lw=2.2, zorder=3)
    for y, text in ((60, "1 min"), (HOUR, "1 hour"), (DAY, "1 day"), (7 * DAY, "1 week")):
        ax.axhline(y, color=RULE, lw=0.8, ls="--", zorder=0)
        ax.text(20.4, y * 1.25, text, va="bottom", ha="left", fontsize=7.5, color=REF)
    nist_bits = 2 * math.log2(NIST / math.sqrt(math.pi / 2))
    markers = ((nist_bits, "NIST $2^{32}$ cap", RISK, 1.1, "left"), (96, "96 bits", MID, -1.1, "right"))
    for b, label, color, xoff, ha in markers:
        t = expected_draws(b) / top_rate
        ax.axvline(b, color=color, lw=1.4, ls=(0, (4, 3)), zorder=2)
        ax.text(b + xoff, 3e-5, label, rotation=90, va="bottom", ha=ha, fontsize=8, color=color,
                fontweight="bold", zorder=7)
        ax.plot([b], [t], "o", color=MID, ms=5, zorder=5)
        ax.annotate(human(t), (b, t), xytext=(-7, 7), textcoords="offset points", fontsize=8.5, color=MID,
                    fontweight="bold", ha="right")
    ax.set_yscale("log")
    ax.set_xlabel("Effective IV entropy $b$ (bits)")
    ax.set_ylabel("Expected collision time (s)")
    ax.set_xlim(20, 96)
    ax.set_ylim(1e-5, 1e7)
    ax.grid(True, which="major", color=GRID, lw=0.6, zorder=0)
    style(ax)
    fig.tight_layout()
    fig.savefig(os.path.join(OUTDIR, "colltime_entropy.pdf"), bbox_inches="tight", pad_inches=0.02)


def main():
    os.makedirs(OUTDIR, exist_ok=True)
    rates = load_rates()
    collision_time_figure(rates)
    entropy_figure(max(rates.values()))
    print("d2: figures/colltime_rate.pdf and figures/colltime_entropy.pdf, %s rates"
          % ("measured" if len(sys.argv) > 1 else "paper"))


if __name__ == "__main__":
    main()
