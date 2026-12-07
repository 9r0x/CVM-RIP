#!/usr/bin/env python3
"""Split version of fig:colltime into two standalone panels.

  figures/colltime_rate.pdf     : (main body) expected time to first collision
      and to the NIST 2^32 writes-per-key cap vs forced IV rate R, for several
      entropy levels b.
  figures/colltime_entropy.pdf  : (appendix) expected time to first collision vs
      effective IV entropy b (entropy starvation), 16-core rate.

Logic is copied verbatim from tools/plot_collision_time.py so the two files stay
numerically identical; only the figure decomposition differs.
Rates come from tools/measure_collision.py; edit R_1C/R_4C/R_16C to match a run."""
import os, math
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.ticker import LogLocator

MID = "#00233D"; RISK = "#A33A31"; GRID = "#E6E6E6"; RULE = "#C7C7C7"; REF = "#666666"
plt.rcParams.update({
    "font.family": "sans-serif",
    "font.size": 9,
    "axes.labelsize": 9,
    "axes.labelcolor": MID,
    "xtick.labelsize": 8,
    "ytick.labelsize": 8,
})
def eq(b): return math.sqrt(math.pi / 2) * 2 ** (b / 2)
NIST = 2 ** 32

R_1C, R_4C, R_16C = 9_029_086, 34_392_337, 136_191_863
CORES = [(R_1C, "1 core", (0, (1, 2))),
         (R_4C, "4 cores", (0, (5, 2))),
         (R_16C, "16 cores", "-")]

HOUR, DAY, YEAR = 3600, 86400, 365.25 * 86400
TREFS = [(HOUR, "1 hour"), (DAY, "1 day"), (YEAR, "1 year"), (10 * YEAR, "10 years")]

OUTDIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "figures")
os.makedirs(OUTDIR, exist_ok=True)

def style(ax):
    for s in ("top", "right"): ax.spines[s].set_visible(False)
    for s in ("left", "bottom"): ax.spines[s].set_color(REF)
    ax.tick_params(colors=REF)

def human(s):
    if s < 60: return f"{s:.2g} s"
    if s < 3600: return f"{s/60:.0f} min"
    if s < 86400: return f"{s/3600:.0f} h"
    if s < YEAR: return f"{s/86400:.0f} d"
    return f"{s/YEAR:.1f} yr"

figR, axR = plt.subplots(figsize=(6.4, 3.2))
R = np.logspace(6, np.log10(2e8), 500)
levels = [(96, "full 96-bit IV", MID, 2.4)]
for bb, lab, c, lw in levels:
    axR.plot(R, eq(bb) / R, color=c, lw=lw, label=lab, zorder=2)
axR.plot(R, NIST / R, color=RISK, lw=1.8, ls=(0, (6, 3)), zorder=2,
         label=r"NIST $2^{32}$ cap")
for y, txt in TREFS:
    axR.axhline(y, color=RULE, lw=0.8, ls="--", zorder=0)
    axR.text(R[-1], y, "  " + txt, va="center", ha="left", fontsize=7.5, color=REF)
for Rv, lab, ls in CORES:
    axR.axvline(Rv, color=MID, lw=1.4, ls=ls, zorder=3)
    axR.text(Rv * 1.06, 4e-2, lab, rotation=90, va="bottom", ha="left", fontsize=8,
             color=MID, fontweight="bold",
             bbox=dict(boxstyle="round,pad=0.15", fc="white", ec="none", alpha=0.9))
for Rv, txt, dx, dy, ha in ((R_1C, "1.2 yr", 4, 12, "left"),
                            (R_4C, "119 d", 4, 12, "left"),
                            (R_16C, "30 d", -5, -15, "right")):
    axR.plot([Rv], [eq(96) / Rv], "o", color=MID, ms=5, zorder=6)
    axR.annotate(txt, (Rv, eq(96) / Rv), xytext=(dx, dy), textcoords="offset points",
                 fontsize=8, color=MID, fontweight="bold", ha=ha, zorder=7,
                 bbox=dict(boxstyle="round,pad=0.15", fc="white", ec="none", alpha=0.9))
axR.set_xscale("log"); axR.set_yscale("log")
axR.set_xlabel("Forced IV generation rate (writes/s)")
axR.set_ylabel("Expected time (s)")
axR.set_xlim(R[0], R[-1]); axR.set_ylim(1e-2, 1e10)
axR.xaxis.set_major_locator(LogLocator(base=10, numticks=8))
axR.grid(True, which="major", color=GRID, lw=0.6, zorder=0)
axR.legend(frameon=False, fontsize=8, loc="lower left", labelcolor="linecolor")
style(axR)
figR.tight_layout()
figR.savefig(os.path.join(OUTDIR, "colltime_rate.pdf"), bbox_inches="tight", pad_inches=0.02)

figL, axL = plt.subplots(figsize=(6.4, 2.55))
b = np.linspace(20, 96, 400)
axL.plot(b, eq(b) / R_16C, color=MID, lw=2.2, zorder=3)
LREFS = [(60, "1 min"), (HOUR, "1 hour"), (DAY, "1 day"), (7 * DAY, "1 week")]
for y, txt in LREFS:
    axL.axhline(y, color=RULE, lw=0.8, ls="--", zorder=0)
    axL.text(20.4, y * 1.25, txt, va="bottom", ha="left", fontsize=7.5, color=REF)
b_nist = 2 * math.log2(NIST / math.sqrt(math.pi / 2))
for bb, lab, color, xoff, ha in [(b_nist, "NIST $2^{32}$ cap", RISK, 1.1, "left"),
                                 (96, "96 bits", MID, -1.1, "right")]:
    t = eq(bb) / R_16C
    axL.axvline(bb, color=color, lw=1.4, ls=(0, (4, 3)), zorder=2)
    axL.text(bb + xoff, 3e-5, lab, rotation=90, va="bottom", ha=ha,
             fontsize=8, color=color, fontweight="bold", zorder=7)
    axL.plot([bb], [t], "o", color=MID, ms=5, zorder=5)
    axL.annotate(human(t), (bb, t), xytext=(-7, 7), textcoords="offset points",
                 fontsize=8.5, color=MID, fontweight="bold", ha="right")
axL.set_yscale("log")
axL.set_xlabel("Effective IV entropy $b$ (bits)")
axL.set_ylabel("Expected collision time (s)")
axL.set_xlim(20, 96); axL.set_ylim(1e-5, 1e7)
axL.grid(True, which="major", color=GRID, lw=0.6, zorder=0)
style(axL)
figL.tight_layout()
figL.savefig(os.path.join(OUTDIR, "colltime_entropy.pdf"), bbox_inches="tight", pad_inches=0.02)

print("saved figures/colltime_rate.pdf and figures/colltime_entropy.pdf")
