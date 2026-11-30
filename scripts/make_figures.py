"""Generate the README figures from PostgreSQL.

Run after the database is loaded and notebooks/forecast.ipynb has written forecast_results:
    python3 scripts/make_figures.py

Writes PNGs to docs/img/.
"""
import os
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.dates as mdates
import numpy as np
import pandas as pd
from sqlalchemy import create_engine

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "docs" / "img"
OUT.mkdir(parents=True, exist_ok=True)

# Password from the environment, falling back to .env (never hard-coded)
env_file = ROOT / ".env"
env = dict(l.strip().split("=", 1) for l in env_file.read_text().splitlines() if "=" in l) if env_file.exists() else {}
password = os.environ.get("POSTGRES_PASSWORD", env.get("POSTGRES_PASSWORD"))
engine = create_engine(f"postgresql+psycopg://grocery:{password}@localhost:5432/grocery")

# Palette: categorical slots 1-2 + neutral inks (light surface)
BLUE, ORANGE = "#257de0", "#f47230"
INK, INK_2, GRID, MUTED = "#191919", "#666666", "#e6e6e6", "#b3b3b3"

plt.rcParams.update({
    "figure.dpi": 110, "savefig.dpi": 150, "savefig.bbox": "tight",
    "figure.facecolor": "white", "axes.facecolor": "white",
    "font.size": 10, "axes.titlesize": 12, "axes.titleweight": "bold", "axes.titlelocation": "left",
    "axes.edgecolor": MUTED, "axes.labelcolor": INK_2, "text.color": INK,
    "xtick.color": INK_2, "ytick.color": INK_2,
    "axes.grid": True, "grid.color": GRID, "grid.linewidth": 0.8,
    "axes.spines.top": False, "axes.spines.right": False,
    "legend.frameon": False,
})


def nice(name):
    """'GROCERY II' -> 'Grocery II' (str.title() would give 'Grocery Ii')."""
    return " ".join(w if w in ("I", "II") else w.capitalize() for w in name.split(" "))


def save(fig, name):
    fig.savefig(OUT / name)
    plt.close(fig)
    print("wrote", OUT / name)


# ---------------------------------------------------------------------------
# 1. Total daily sales, national holidays and the 2016 earthquake
# ---------------------------------------------------------------------------
daily = pd.read_sql("""
    WITH nh AS (
        SELECT DISTINCT date FROM holidays_events
        WHERE locale = 'National' AND type IN ('Holiday','Transfer','Bridge','Additional')
          AND transferred = FALSE
    )
    SELECT s.date, sum(s.sales) AS total_sales, bool_or(nh.date IS NOT NULL) AS is_national_holiday
    FROM sales s LEFT JOIN nh USING (date)
    GROUP BY s.date ORDER BY s.date
""", engine, parse_dates=["date"])

fig, ax = plt.subplots(figsize=(11, 4.2))
ax.plot(daily.date, daily.total_sales / 1e3, color=BLUE, lw=0.8, label="Daily total sales")
h = daily[daily.is_national_holiday]
ax.scatter(h.date, h.total_sales / 1e3, s=16, color=ORANGE, edgecolor="white", lw=0.8,
           zorder=3, label="National holiday")
eq = pd.Timestamp("2016-04-16")
ax.axvline(eq, color=INK_2, lw=1, ls="--")
ax.annotate("Earthquake\n2016-04-16", xy=(eq, 1250), xytext=(8, 0), textcoords="offset points",
            color=INK_2, fontsize=9, va="center")
jan1 = daily[(daily.date.dt.month == 1) & (daily.date.dt.day == 1)]
ax.annotate("1 Jan: most stores closed", xy=(jan1.date.iloc[2], jan1.total_sales.iloc[2] / 1e3),
            xytext=(12, 10), textcoords="offset points", color=INK_2, fontsize=9,
            arrowprops=dict(arrowstyle="-", color=MUTED))
ax.set_title("Total daily sales, all 54 stores (2013-01-01 to 2017-08-15)")
ax.set_ylabel("Units sold (thousands)")
ax.set_ylim(0, None)
ax.xaxis.set_major_locator(mdates.YearLocator())
ax.xaxis.set_major_formatter(mdates.DateFormatter("%Y"))
ax.legend(loc="upper left")
save(fig, "01_daily_sales.png")


# ---------------------------------------------------------------------------
# 2. Pareto of product families
# ---------------------------------------------------------------------------
fam = pd.read_sql("SELECT family, sum(sales) AS s FROM sales GROUP BY family ORDER BY s DESC", engine)
fam["share"] = 100 * fam.s / fam.s.sum()
fam["cum"] = fam.share.cumsum()
n80 = int((fam.cum - fam.share < 80).sum())          # same rule as sql/21_pareto_families.sql

fig, ax = plt.subplots(figsize=(11, 4.8))
x = np.arange(len(fam))
colors = [BLUE if i < n80 else MUTED for i in x]
ax.bar(x, fam.share, color=colors, width=0.8, label="Share of total sales")
ax.plot(x, fam.cum, color=ORANGE, lw=2, marker="o", ms=4, label="Cumulative share")
ax.axhline(80, color=INK_2, lw=1, ls="--")
ax.text(len(fam) - 0.5, 81.5, "80%", ha="right", color=INK_2, fontsize=9)
ax.annotate(f"Top {n80} of {len(fam)} families = {fam.cum.iloc[n80 - 1]:.1f}% of sales",
            xy=(n80 - 1, fam.cum.iloc[n80 - 1]), xytext=(30, -40), textcoords="offset points",
            fontsize=9, color=INK, arrowprops=dict(arrowstyle="-", color=MUTED))
ax.set_xticks(x, fam.family.map(nice), rotation=60, ha="right", fontsize=8)
ax.set_ylim(0, 105)
ax.set_ylabel("% of total units sold")
ax.set_title("Pareto: product families by share of sales (2013-2017)")
ax.grid(axis="x", visible=False)
ax.legend(loc="center right")
save(fig, "02_pareto_families.png")


# ---------------------------------------------------------------------------
# 3. Actual vs predicted for 3 example series on the 16-day holdout
# ---------------------------------------------------------------------------
examples = [(44, "GROCERY I", "high volume"),
            (3, "BEVERAGES", "dip on 1 Aug = promotions missing in source data"),
            (44, "SCHOOL AND OFFICE SUPPLIES", "back-to-school spike, model's worst family")]

fr = pd.read_sql("""
    SELECT date, store_nbr, family, actual, pred_model, pred_mean
    FROM forecast_results WHERE split = 'holdout'
""", engine, parse_dates=["date"])
hist = pd.read_sql("""
    SELECT date, store_nbr, family, sales FROM sales
    WHERE date >= '2017-06-01'
      AND (store_nbr, family) IN ((44, 'GROCERY I'), (3, 'BEVERAGES'), (44, 'SCHOOL AND OFFICE SUPPLIES'))
""", engine, parse_dates=["date"])
ho_start = fr.date.min()

fig, axes = plt.subplots(len(examples), 1, figsize=(11, 9), sharex=True)
for ax, (store, family, note) in zip(axes, examples):
    a = hist[(hist.store_nbr == store) & (hist.family == family)].sort_values("date")
    p = fr[(fr.store_nbr == store) & (fr.family == family)].sort_values("date")
    ax.axvspan(ho_start - pd.Timedelta(hours=12), p.date.max() + pd.Timedelta(hours=12),
               color="#f3f3f3", zorder=0)
    ax.plot(a.date, a.sales, color=INK, lw=1.5, label="Actual")
    ax.plot(p.date, p.pred_model, color=BLUE, lw=2, marker="o", ms=4, label="HistGradientBoosting")
    ax.plot(p.date, p.pred_mean, color=ORANGE, lw=2, ls="--", label="Baseline: mean of days 16-43")
    ax.set_title(f"Store {store} · {nice(family)}  ({note})", fontsize=11)
    ax.set_ylabel("Units sold")
    ax.set_ylim(0, None)
axes[0].text(ho_start, axes[0].get_ylim()[1] * 0.97, "  16-day holdout", va="top", color=INK_2, fontsize=9)
axes[-1].xaxis.set_major_formatter(mdates.DateFormatter("%d %b"))
fig.suptitle("Actual vs. forecast on the holdout (2017-07-31 to 2017-08-15)",
             x=0.01, ha="left", fontsize=13, fontweight="bold")
fig.tight_layout(rect=(0, 0, 1, 0.94))
handles, labels = axes[0].get_legend_handles_labels()
fig.legend(handles, labels, loc="upper left", ncol=3, bbox_to_anchor=(0.01, 0.965))
save(fig, "03_actual_vs_forecast.png")


# ---------------------------------------------------------------------------
# 4. Holdout RMSLE by family: model vs. best baseline
# ---------------------------------------------------------------------------
fr["le_model"] = (np.log1p(fr.pred_model) - np.log1p(fr.actual)) ** 2
fr["le_base"] = (np.log1p(fr.pred_mean) - np.log1p(fr.actual)) ** 2
err = (fr.groupby("family")[["le_model", "le_base"]].mean() ** 0.5).sort_values("le_model")
overall_model = np.sqrt(fr.le_model.mean())

fig, ax = plt.subplots(figsize=(9, 10))
y = np.arange(len(err))
ax.barh(y + 0.2, err.le_base, height=0.38, color=ORANGE, label="Baseline: mean of days 16-43")
ax.barh(y - 0.2, err.le_model, height=0.38, color=BLUE, label="HistGradientBoosting")
ax.axvline(overall_model, color=INK_2, lw=1, ls="--")
ax.text(overall_model + 0.02, len(err) - 0.3, f"model overall {overall_model:.3f}", color=INK_2, fontsize=9)
ax.set_yticks(y, err.index.map(nice), fontsize=8.5)
ax.set_xlabel("RMSLE on holdout (lower is better)")
ax.set_title("Forecast error by product family")
ax.grid(axis="y", visible=False)
ax.legend(loc="lower right")
save(fig, "04_error_by_family.png")
