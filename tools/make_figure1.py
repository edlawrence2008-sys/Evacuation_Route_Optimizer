"""Generate the Figure 1 IPO-Feedback diagram for the manuscript.

Run from the project root:
    python tools/make_figure1.py
"""
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, FancyArrowPatch


def box(ax, x, y, w, h, title, body, color):
    patch = FancyBboxPatch(
        (x, y), w, h,
        boxstyle="round,pad=0.02,rounding_size=0.02",
        linewidth=1.4, edgecolor="#2b3440", facecolor=color,
    )
    ax.add_patch(patch)
    ax.text(x + w / 2, y + h - 0.035, title, ha="center", va="top",
            fontsize=13, fontweight="bold", color="#1b2430")
    ax.text(x + 0.02, y + h - 0.095, body, ha="left", va="top",
            fontsize=8.4, color="#1b2430", linespacing=1.35)


def arrow(ax, start, end, color="#2b3440", rad=0.0, width=1.4):
    ax.add_patch(FancyArrowPatch(
        start, end, arrowstyle="-|>", mutation_scale=14,
        linewidth=width, color=color,
        connectionstyle=f"arc3,rad={rad}",
    ))


def main():
    path = Path(__file__).resolve().parents[1] / "docs" / "Research paper" / "conceptualframework_ipo_f.png"
    fig, ax = plt.subplots(figsize=(16, 9))
    ax.set_xlim(0, 1)
    ax.set_ylim(0, 1)
    ax.axis("off")
    fig.patch.set_facecolor("#f7f8fa")

    ax.text(0.5, 0.965, "Input - Process - Output - Feedback framework",
            ha="center", va="top", fontsize=17, fontweight="bold", color="#1b2430")
    ax.text(0.5, 0.925,
            "Controlled comparison of ten exit-assignment conditions under one pedestrian model, one navigation layer, one objective and one budget rule",
            ha="center", va="top", fontsize=9.5, color="#3b4652")

    box(ax, 0.025, 0.40, 0.25, 0.45, "INPUT (controlled)", (
        "- Fixed 30 x 20 m voxel fixture\n"
        "- 4 exits, 1.2 / 1.6 / 1.1 / 0.7 / 0.4 p/s\n"
        "- 150 agents, 1.0 m spawn clearance\n"
        "- Desired speed 1.34 +/- 0.26 m/s\n"
        "- Pre-movement lognormal, mean 6.0 s\n"
        "- Weighted A* navigation; ACO/PSO/flow settings\n"
        "- Balanced objective (1.0 / 0.4 / 0.3)\n"
        "- 4 m cohorts, cap 60, 2000 ms budget\n"
        "- Seeded run; single solve for S1/S2"
    ), "#dce9f7")

    box(ax, 0.325, 0.34, 0.35, 0.55, "PROCESS", (
        "1. Build spatial cohorts\n"
        "2. Bake one cost field per exit\n"
        "3. Score candidate assignments\n"
        "4. Validate and apply\n"
        "5. Social Force movement\n"
        "6. Exit admission and queueing\n"
        "7. Record snapshots, events and solves\n\n"
        "Ten conditions:\n"
        "C0 logit baseline   C1 nearest\n"
        "C2 equal split      C3 capacity greedy\n"
        "C4 congestion greedy C5 local search\n"
        "C6 ACO              C7 PSO\n"
        "C8 static flow      C9 time-expanded flow\n\n"
        "Exact exhaustive search is a small-instance reference only."
    ), "#e8edf3")

    box(ax, 0.72, 0.40, 0.255, 0.45, "OUTPUT (measured)", (
        "- Total, mean, median, P95, max time\n"
        "- Individual time distribution\n"
        "- Exit shares and assigned counts\n"
        "- Local density, queue length and wait\n"
        "- Contact-force exposure\n"
        "- Route changes and switches\n"
        "- Solver and pipeline time\n"
        "- Predicted vs measured completion\n"
        "- Incomplete/censored runs reported"
    ), "#e2f2e5")

    arrow(ax, (0.278, 0.625), (0.322, 0.625))
    arrow(ax, (0.678, 0.625), (0.717, 0.625))

    # Feedback arc from output bottom to process bottom.
    arrow(ax, (0.845, 0.395), (0.50, 0.325), color="#b26a00", rad=0.28, width=1.8)
    ax.text(0.675, 0.295,
            "FEEDBACK: S1/S2 keep one accepted assignment (single solve).\n"
            "S3/S4 were dropped after the 300-agent density pilot.",
            ha="center", va="top", fontsize=8.8, color="#8a5200")

    ax.text(0.5, 0.085,
            "Scope: exit assignment, not route optimisation; no hazard, fire, smoke or real-building validation claim. "
            "The 300-agent cell did not complete; the validated primary design uses 150 agents.",
            ha="center", va="top", fontsize=8.5, color="#3b4652",
            bbox=dict(boxstyle="round,pad=0.35", facecolor="#fff8e8", edgecolor="#d9c48a"))

    path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(path, dpi=200, bbox_inches="tight", facecolor=fig.get_facecolor())
    plt.close(fig)
    print(path)


if __name__ == "__main__":
    main()
