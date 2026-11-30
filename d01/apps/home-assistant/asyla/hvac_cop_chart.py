#!/usr/bin/env python3
"""Draw the heat pump's COP by 5 °F outdoor band as an SVG for Home Assistant. Read-only but for the SVG.

packages/hvac_cop_chart.yaml runs it at 09:30 and at each Home Assistant start; the "Heat pump COP"
dashboard (dashboards/hvac-cop.yaml) shows the file at /local/hvac_cop.svg. The operator's spec
(2026-11-30): COP up, outdoor temperature across; each point is the running average of its 5 °F
band's nights; a band with no night has no point, a band with one night shows that one; a smoothed
curve runs through all the points.

    hvac_cop_chart.py                     # season so far from trends Prometheus, write the SVG
    hvac_cop_chart.py --out FILE --now 2026-11-30T12:00:00-06:00

The nights are hvac_experiment.nights() (the winter experiment's records, complete nights only).
Nothing measures the heat the heat pump delivers, so the house is the meter:

    fit        on the gas nights with furnace heat, least squares with no intercept:
               furnace kWh = UA × °F-hours − gains × hours. UA is the heat loss per °F, gains the
               steady heat from people, appliances and the sun's leftovers that the furnace did not
               have to make. 2026-11-12 to 11-29: UA 112 W/°F, gains 1.9 kW, from 6 gas nights.
    night COP  on a heat pump night (comfort-stopped ones too): heat = UA × °F-hours − gains × hours
               − any furnace heat that night, over the heat pump's kWh (outdoor unit and blower).
               A night with under MIN_HEAT_KWH of heat is left out: the fit's gas-night residuals
               reach about 3 kWh, so a small heat figure is mostly error (11-26 at 54 °F: 1.4 kWh
               used, heat −0.2 kWh).
    band       mean of its nights' COPs, drawn at the band's middle temperature.
    curve      monotone cubic (Fritsch-Carlson) through the band points: it bends smoothly but
               never overshoots a point, and it stops at the first and last point.

This is not the mail's band COP (hvac_experiment.bands): that one needs 2 gas and 2 heat pump nights
in the same band and pools them. The two read differently while the season is short.

The SVG carries its own light and dark colours (prefers-color-scheme). It is written to a temporary
file beside the target and then renamed over it, so Home Assistant never serves half a file.
It prints one JSON line: written, nights, bands [{band_f, cop, nights}], ua_w_per_f, gains_w.
Exit 0 written; 2 Prometheus failed or the deadline passed (the old SVG stays). Same Prometheus and
deadline as report_hvac_cycles.py (10 s a request, 45 s in all). Standard library only.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import os
import sys
from pathlib import Path
from xml.sax.saxutils import escape

import report_hvac_cycles as report
import hvac_experiment as exp

OUT = "/config/www/hvac_cop.svg"
MIN_HEAT_KWH = 5.0
MIN_GAS_NIGHTS = 3
BAND_F = exp.BAND_F
HP_KINDS = exp.HP_KINDS


# ---- figures (pure) ----------------------------------------------------------------------------

def hours(n: dict) -> float:
    return n["minutes"]["night"] / 60


def fit_house(nights: list[dict]) -> dict | None:
    """UA (kWh per °F-hour) and gains (kW) from the complete gas nights with furnace heat, or None."""
    gas = [n for n in nights if n["complete"] and n["kind"] == "gas" and n["deg_f_hours"] and n["furnace_kwh"] > 0]
    if len(gas) < MIN_GAS_NIGHTS:
        return None
    rows = [(n["deg_f_hours"], hours(n), n["furnace_kwh"]) for n in gas]
    sxx = sum(a * a for a, _, _ in rows)
    syy = sum(b * b for _, b, _ in rows)
    sxy = sum(a * b for a, b, _ in rows)
    sxz = sum(a * z for a, _, z in rows)
    syz = sum(b * z for _, b, z in rows)
    det = sxx * syy - sxy * sxy
    if abs(det) < 1e-9 * sxx * syy:
        return None
    ua = (sxz * syy - syz * sxy) / det
    gains = -(sxx * syz - sxy * sxz) / det
    if ua <= 0:
        return None
    return {"ua": ua, "gains": gains, "gas_nights": len(gas)}


def night_cops(nights: list[dict], fit: dict) -> list[dict]:
    """Each complete heat pump night with enough heat: {night, outdoor_f, heat_kwh, kwh, cop}."""
    out = []
    for n in nights:
        if not n["complete"] or n["kind"] not in HP_KINDS or not n["deg_f_hours"] or n["kwh"] <= 0:
            continue
        heat = fit["ua"] * n["deg_f_hours"] - fit["gains"] * hours(n) - n["furnace_kwh"]
        if heat < MIN_HEAT_KWH:
            continue
        out.append({"night": n.get("night"), "outdoor_f": n["outdoor_f"], "heat_kwh": round(heat, 2),
                    "kwh": n["kwh"], "cop": heat / n["kwh"]})
    return out


def band_points(cops: list[dict]) -> list[dict]:
    """One point per band that has a night: the mean COP at the band's middle, lowest band first."""
    by: dict[int, list[float]] = {}
    for c in cops:
        by.setdefault(exp.band_of(c["outdoor_f"]), []).append(c["cop"])
    return [{"band_f": [lo, lo + BAND_F], "x": lo + BAND_F / 2, "cop": sum(v) / len(v), "nights": len(v)}
            for lo, v in sorted(by.items())]


def smooth(px: list[float], py: list[float], steps: int = 24) -> list[tuple[float, float]]:
    """Monotone cubic Hermite (Fritsch-Carlson) through the points; [] for fewer than two."""
    n = len(px)
    if n < 2:
        return []
    d = [(py[i + 1] - py[i]) / (px[i + 1] - px[i]) for i in range(n - 1)]
    m = [d[0]] + [0.0 if d[i - 1] * d[i] <= 0 else (d[i - 1] + d[i]) / 2 for i in range(1, n - 1)] + [d[-1]]
    for i in range(n - 1):
        if d[i] == 0:
            m[i] = m[i + 1] = 0.0
            continue
        a, b = m[i] / d[i], m[i + 1] / d[i]
        s = a * a + b * b
        if s > 9:
            t = 3 / math.sqrt(s)
            m[i], m[i + 1] = t * a * d[i], t * b * d[i]
    out = []
    for i in range(n - 1):
        h = px[i + 1] - px[i]
        for k in range(steps + (1 if i == n - 2 else 0)):
            t = k / steps
            h00, h10 = 2 * t ** 3 - 3 * t ** 2 + 1, t ** 3 - 2 * t ** 2 + t
            h01, h11 = -2 * t ** 3 + 3 * t ** 2, t ** 3 - t ** 2
            out.append((px[i] + t * h, h00 * py[i] + h10 * h * m[i] + h01 * py[i + 1] + h11 * h * m[i + 1]))
    return out


# ---- drawing (pure) ----------------------------------------------------------------------------

W, H, PAD_L, PAD_R, PAD_T, PAD_B = 720, 420, 64, 24, 60, 56
# Reference palette (dataviz skill, palette.md): categorical slot 1 blue, chart surface and ink, both modes.
STYLE = """
.bg{fill:#fcfcfb}.ink{fill:#0b0b0b}.ink2{fill:#52514e}.grid{stroke:#e4e3df}.axis{stroke:#a9a8a2}
.line{stroke:#2a78d6;fill:none}.dot{fill:#2a78d6;stroke:#fcfcfb}
@media (prefers-color-scheme: dark){
.bg{fill:#1a1a19}.ink{fill:#f0efec}.ink2{fill:#c3c2b7}.grid{stroke:#33332f}.axis{stroke:#5f5e59}
.line{stroke:#3987e5}.dot{fill:#3987e5;stroke:#1a1a19}}
"""


def svg(points: list[dict], nights: int, drawn: str, note: str = "") -> str:
    lows = [p["band_f"][0] for p in points] or [20]
    highs = [p["band_f"][1] for p in points] or [50]
    x0 = min(0, math.floor(min(lows) / 10) * 10)
    x1 = max(60, math.ceil(max(highs) / 10) * 10)
    y1 = max(4, math.ceil(max((p["cop"] for p in points), default=0) + 0.5))
    sx = lambda x: PAD_L + (x - x0) / (x1 - x0) * (W - PAD_L - PAD_R)  # noqa: E731
    sy = lambda y: H - PAD_B - y / y1 * (H - PAD_T - PAD_B)  # noqa: E731
    sub = (f"Mean of each 5 °F band's heat pump nights · {nights} night{'s' if nights != 1 else ''} · drawn {drawn}")
    o = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" '
         f'font-family="system-ui,-apple-system,Segoe UI,sans-serif" role="img" '
         f'aria-label="Heat pump COP by outdoor temperature">',
         f"<style>{STYLE}</style>",
         f'<rect class="bg" width="{W}" height="{H}"/>',
         f'<text class="ink" x="{PAD_L}" y="26" font-size="16" font-weight="600">Heat pump COP by outdoor temperature</text>',
         f'<text class="ink2" x="{PAD_L}" y="44" font-size="12">{escape(sub)}</text>']
    for y in range(0, y1 + 1):
        o.append(f'<line class="grid" x1="{PAD_L}" x2="{W - PAD_R}" y1="{sy(y):.1f}" y2="{sy(y):.1f}" stroke-width="1"/>')
        o.append(f'<text class="ink2" x="{PAD_L - 8}" y="{sy(y) + 4:.1f}" font-size="11" text-anchor="end">{y}</text>')
    for x in range(x0, x1 + 1, BAND_F):
        o.append(f'<line class="axis" x1="{sx(x):.1f}" x2="{sx(x):.1f}" y1="{H - PAD_B}" y2="{H - PAD_B + 4}"/>')
        if x % 10 == 0:
            o.append(f'<text class="ink2" x="{sx(x):.1f}" y="{H - PAD_B + 18}" font-size="11" text-anchor="middle">{x}</text>')
    o.append(f'<text class="ink2" x="{(PAD_L + W - PAD_R) / 2}" y="{H - 12}" font-size="12" '
             f'text-anchor="middle">Outdoor temperature, night mean (°F)</text>')
    o.append(f'<text class="ink2" transform="translate(18 {(PAD_T + H - PAD_B) / 2}) rotate(-90)" font-size="12" '
             f'text-anchor="middle">COP</text>')
    curve = smooth([p["x"] for p in points], [p["cop"] for p in points])
    if curve:
        d = "M" + " L".join(f"{sx(x):.1f},{sy(y):.1f}" for x, y in curve)
        o.append(f'<path class="line" d="{d}" stroke-width="2" stroke-linejoin="round"/>')
    for p in points:
        lo, hi = p["band_f"]
        k = p["nights"]
        cx, cy = sx(p["x"]), sy(p["cop"])
        o.append(f'<g><title>{lo} to {hi} °F: COP {p["cop"]:.2f} from {k} night{"s" if k != 1 else ""}</title>'
                 f'<circle class="dot" cx="{cx:.1f}" cy="{cy:.1f}" r="5" stroke-width="2"/>'
                 f'<text class="ink" x="{cx:.1f}" y="{cy - 12:.1f}" font-size="11" text-anchor="middle">{p["cop"]:.2f}</text>'
                 f'<text class="ink2" x="{cx:.1f}" y="{cy + 21:.1f}" font-size="10" text-anchor="middle">n={k}</text></g>')
    if not points:
        o.append(f'<text class="ink2" x="{(PAD_L + W - PAD_R) / 2}" y="{(PAD_T + H - PAD_B) / 2}" font-size="13" '
                 f'text-anchor="middle">{escape(note or "No heat pump night has enough data yet")}</text>')
    o.append("</svg>")
    return "\n".join(o) + "\n"


def chart(nights: list[dict], drawn: str) -> tuple[str, dict]:
    """(SVG text, summary) from the night records."""
    fit = fit_house(nights)
    if fit is None:
        note = f"Not enough gas nights yet to measure the house (needs {MIN_GAS_NIGHTS})"
        return svg([], 0, drawn, note), {"nights": 0, "bands": [], "ua_w_per_f": None, "gains_w": None}
    cops = night_cops(nights, fit)
    points = band_points(cops)
    summary = {"nights": len(cops),
               "bands": [{"band_f": p["band_f"], "cop": round(p["cop"], 2), "nights": p["nights"]} for p in points],
               "ua_w_per_f": round(fit["ua"] * 1000, 1), "gains_w": round(fit["gains"] * 1000),
               "gas_nights": fit["gas_nights"]}
    return svg(points, len(cops), drawn), summary


def write_atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp")
    tmp.write_text(text, encoding="utf-8")
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--out", default=OUT)
    p.add_argument("--now", help="ISO time (default now)")
    p.add_argument("--url", default=report.PROM)
    a = p.parse_args()
    now = dt.datetime.fromisoformat(a.now) if a.now else dt.datetime.now(dt.timezone.utc)
    if now.tzinfo is None:
        now = now.replace(tzinfo=exp.TZ)
    try:
        nights = exp.nights(a.url.rstrip("/"), report.http_get, int(now.timestamp()))
    except (report.DeadlinePassed, OSError, RuntimeError, ValueError) as e:
        print(f"[ERROR] {a.url}: {e}", file=sys.stderr)
        return 2
    text, summary = chart(nights, now.astimezone(exp.TZ).strftime("%Y-%m-%d %H:%M"))
    write_atomic(Path(a.out), text)
    print(json.dumps({"written": a.out} | summary))
    return 0


if __name__ == "__main__":
    sys.exit(main())
