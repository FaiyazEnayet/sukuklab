"""Animate the recorded SukukLab cash-flow price curve.

Reads the recorded cash flows in portfolio_ui/animation-data.json and
writes docs/demo.gif: the price of the illustrative 5.06% fixed-profit
cash flows as the market yield sweeps from 2% to 9%. Run from the
repository root after installing portfolio_ui/requirements-gif.txt.
"""
import base64
import io
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "portfolio_ui"))

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from PIL import Image
from fontTools.ttLib import TTFont
from matplotlib import font_manager

from configs import CONFIGS

CONFIG = CONFIGS["sukuklab"]
FONTS = json.loads((ROOT / "portfolio_ui/fonts.json").read_text(encoding="utf8"))


def register(family):
    """Extract a bundled font to the cache and register it with matplotlib."""
    cache = ROOT / ".cache/gif-fonts"
    cache.mkdir(parents=True, exist_ok=True)
    path = cache / (family.replace(" ", "") + ".ttf")
    if not path.exists():
        raw = base64.b64decode(re.findall(r"base64,([^\)]+)", FONTS[family])[-1])
        font = TTFont(io.BytesIO(raw))
        font.flavor = None
        font.save(path)
    font_manager.fontManager.addfont(str(path))
    return font_manager.FontProperties(fname=str(path)).get_name()


def main():
    bg, surface, text, muted, accent, line = CONFIG["colors"]
    body = register(CONFIG["body"])
    title = register(CONFIG["display"])
    data = json.loads(
        (ROOT / "portfolio_ui/animation-data.json").read_text(encoding="utf8"))
    cashflows = data["sukuk"]["cashflows"]
    times = np.array([row["t"] for row in cashflows])
    amounts = np.array([row["amount"] for row in cashflows])
    yields = np.linspace(0.02, 0.09, 120)
    prices = np.array([(amounts / (1 + y / 2) ** (2 * times)).sum()
                       for y in yields])

    plt.rcParams.update({
        "font.family": body, "font.size": 10, "text.color": text,
        "axes.labelcolor": muted, "xtick.color": muted,
        "ytick.color": muted, "axes.edgecolor": line,
        "axes.facecolor": surface, "figure.facecolor": bg,
        "grid.color": line, "grid.alpha": 0.5,
        "legend.facecolor": surface, "legend.edgecolor": line,
        "legend.labelcolor": text,
    })

    frames = []
    for frame in range(32):
        progress = (frame + 1) / 32
        fig, ax = plt.subplots(figsize=(10, 6))
        fig.subplots_adjust(left=0.13, right=0.96, top=0.81, bottom=0.14)
        fig.text(0.075, 0.94, CONFIG["name"], fontfamily=title,
                 fontsize=25, color=text)
        ax.grid(True, axis="both")
        ax.spines[["top", "right"]].set_visible(False)
        y = 0.02 + 0.07 * progress
        price = float((amounts / (1 + y / 2) ** (2 * times)).sum())
        ax.plot(yields * 100, prices, color=accent, lw=2)
        ax.scatter([y * 100], [price], color=accent, s=80, zorder=3)
        ax.axvline(y * 100, color=muted, lw=1, ls=":")
        ax.set(xlabel="Market yield \u00b7 nominal semiannual \u00b7 %",
               ylabel="Price \u00b7 currency units per 1,000 face")
        fig.text(0.075, 0.875,
                 "Illustrative fixed-profit cash flows \u00b7 5.06% annual "
                 "profit \u00b7 Actual/365",
                 fontsize=10, color=muted)
        ax.text(0.97, 0.93, f"Yield {y:.2%}\nPrice {price:,.2f}",
                transform=ax.transAxes, ha="right", va="top",
                fontsize=14, color=text)
        buf = io.BytesIO()
        fig.savefig(buf, format="png", dpi=105, facecolor=bg)
        plt.close(fig)
        buf.seek(0)
        frames.append(Image.open(buf).convert("RGB").quantize(
            colors=192, method=Image.Quantize.MEDIANCUT))

    dest = ROOT / "docs/demo.gif"
    dest.parent.mkdir(exist_ok=True)
    frames[0].save(dest, save_all=True, append_images=frames[1:],
                   duration=[155] * (len(frames) - 1) + [1500], loop=0,
                   optimize=True, disposal=2)
    print(f"Wrote docs/demo.gif ({len(frames)} frames, "
          f"{dest.stat().st_size} bytes) from recorded cash flows")


if __name__ == "__main__":
    main()
