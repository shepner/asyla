#!/usr/bin/env python3
"""d01 home-assistant: the heat pump COP chart (asyla/hvac_cop_chart.py, packages/hvac_cop_chart.yaml,
dashboards/hvac-cop.yaml).

    python3 scripts/tests/test_home_assistant_hvac_cop_chart.py

1. The house fit recovers a known UA and gains from gas nights; under 3 gas nights, or none with
   furnace heat, there is no fit.
2. Night COPs: heat pump and comfort-stopped nights only, complete only, furnace heat taken off,
   nights under 5 kWh of heat left out.
3. Band points: the mean of the band's nights at the band's middle; a band with one night is that
   night; no night, no point.
4. The curve passes through every point, stays inside each pair of neighbours (no overshoot), and
   is empty for fewer than two points.
5. The SVG parses as XML; no point gives the empty note and no curve, one point a dot and no curve,
   two or more a curve; both colour schemes are present; the file is replaced whole.
6. home-assistant.sh up installs dashboards/ and creates www/; verify compares dashboards/.
7. With docker and the image pinned in compose.yml: check_config accepts the dashboard and the
   package, and the script loads on the image's python3 (no network: exit 2, its own error line).
Standard library only. Nothing reaches a host, Home Assistant or Prometheus.
"""
from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
APP = REPO / "d01" / "apps" / "home-assistant"
sys.path.insert(0, str(APP / "asyla"))
sys.path.insert(0, str(HERE))
import hvac_cop_chart as cc  # noqa: E402
import test_home_assistant_hvac as base  # noqa: E402

SVG_NS = "{http://www.w3.org/2000/svg}"
UA, GAINS = 0.110, 1.8          # kWh per °F-hour, kW


def rec(kind: str, out_f: float, dfh: float, kwh: float = 0.0, furnace_kwh: float | None = None,
        complete: bool = True, night: str = "2026-11-20") -> dict:
    """A night as hvac_experiment.night_record() gives it, with the fields the chart reads."""
    if furnace_kwh is None:
        furnace_kwh = UA * dfh - GAINS * 12 if kind == "gas" else 0.0
    return {"night": night, "kind": kind, "outdoor_f": out_f, "deg_f_hours": dfh, "kwh": kwh,
            "furnace_kwh": furnace_kwh, "minutes": {"night": 720}, "complete": complete}


GAS = [rec("gas", 24.0, 530.0), rec("gas", 32.0, 430.0), rec("gas", 43.0, 300.0), rec("gas", 30.0, 450.0)]


class Fit(unittest.TestCase):
    def test_recovers_ua_and_gains(self):
        f = cc.fit_house(GAS)
        self.assertAlmostEqual(f["ua"], UA, places=6)
        self.assertAlmostEqual(f["gains"], GAINS, places=4)
        self.assertEqual(f["gas_nights"], 4)

    def test_too_few_gas_nights(self):
        self.assertIsNone(cc.fit_house(GAS[:2]))
        no_heat = [rec("gas", 56.0, 200.0, furnace_kwh=0.0)] * 3
        self.assertIsNone(cc.fit_house(GAS[:2] + no_heat))
        incomplete = [dict(GAS[2], complete=False), dict(GAS[3], complete=False)]
        self.assertIsNone(cc.fit_house(GAS[:2] + incomplete))
        hp = [rec("heat_pump", 30.0, 450.0, kwh=10.0)] * 3
        self.assertIsNone(cc.fit_house(GAS[:2] + hp))


class NightCops(unittest.TestCase):
    def setUp(self):
        self.fit = {"ua": UA, "gains": GAINS, "gas_nights": 4}

    def test_heat_over_kwh(self):
        (c,) = cc.night_cops([rec("heat_pump", 33.0, 426.0, kwh=11.5)], self.fit)
        heat = UA * 426.0 - GAINS * 12
        self.assertAlmostEqual(c["cop"], heat / 11.5)
        self.assertAlmostEqual(c["heat_kwh"], round(heat, 2))

    def test_furnace_heat_taken_off_and_comfort_stopped_counts(self):
        (c,) = cc.night_cops([rec("comfort_stopped", 28.0, 480.0, kwh=12.0, furnace_kwh=4.0)], self.fit)
        self.assertAlmostEqual(c["cop"], (UA * 480.0 - GAINS * 12 - 4.0) / 12.0)

    def test_left_out(self):
        nights = [rec("gas", 30.0, 450.0, kwh=0.1), rec("not_running", 30.0, 450.0, kwh=10.0),
                  rec("heat_pump", 30.0, 450.0, kwh=10.0, complete=False),
                  rec("heat_pump", 30.0, 450.0, kwh=0.0),
                  rec("heat_pump", 54.0, 204.0, kwh=1.4)]      # heat about 0.8 kWh: under 5
        self.assertEqual(cc.night_cops(nights, self.fit), [])


class Bands(unittest.TestCase):
    def test_mean_single_and_missing(self):
        cops = [{"outdoor_f": 27.0, "cop": 2.0}, {"outdoor_f": 29.9, "cop": 2.4},
                {"outdoor_f": 37.5, "cop": 1.5}, {"outdoor_f": 44.0, "cop": 1.8}]
        pts = cc.band_points(cops)
        self.assertEqual([p["band_f"] for p in pts], [[25, 30], [35, 40], [40, 45]])   # no 30-35 point
        self.assertEqual([p["x"] for p in pts], [27.5, 37.5, 42.5])
        self.assertAlmostEqual(pts[0]["cop"], 2.2)
        self.assertEqual(pts[0]["nights"], 2)
        self.assertEqual((pts[1]["cop"], pts[1]["nights"]), (1.5, 1))

    def test_below_zero_band(self):
        (p,) = cc.band_points([{"outdoor_f": -3.0, "cop": 1.2}])
        self.assertEqual(p["band_f"], [-5, 0])


class Smooth(unittest.TestCase):
    def test_through_points_without_overshoot(self):
        px, py = [27.5, 32.5, 37.5, 42.5, 52.5], [2.02, 2.10, 1.36, 1.73, 1.74]
        curve = cc.smooth(px, py)
        for x, y in zip(px, py):
            self.assertTrue(any(abs(cx - x) < 1e-9 and abs(cy - y) < 1e-9 for cx, cy in curve), (x, y))
        self.assertAlmostEqual(curve[0][0], px[0])
        self.assertAlmostEqual(curve[-1][0], px[-1])
        for i in range(len(px) - 1):
            lo, hi = sorted((py[i], py[i + 1]))
            for cx, cy in curve:
                if px[i] <= cx <= px[i + 1]:
                    self.assertGreaterEqual(cy, lo - 1e-9, (i, cx))
                    self.assertLessEqual(cy, hi + 1e-9, (i, cx))
        xs = [c[0] for c in curve]
        self.assertEqual(xs, sorted(xs))

    def test_fewer_than_two(self):
        self.assertEqual(cc.smooth([], []), [])
        self.assertEqual(cc.smooth([30.0], [2.0]), [])


def parse(text: str) -> ET.Element:
    return ET.fromstring(text)


class Svg(unittest.TestCase):
    def pts(self, *xy):
        return [{"band_f": [int(x - 2.5), int(x + 2.5)], "x": x, "cop": y, "nights": 1} for x, y in xy]

    def test_empty(self):
        root = parse(cc.svg([], 0, "2026-11-30 09:30"))
        self.assertEqual(root.findall(f".//{SVG_NS}path"), [])
        self.assertEqual(root.findall(f".//{SVG_NS}circle"), [])
        self.assertIn("No heat pump night has enough data yet", "".join(root.itertext()))

    def test_one_point_no_curve(self):
        root = parse(cc.svg(self.pts((37.5, 1.36)), 1, "2026-11-30 09:30"))
        self.assertEqual(len(root.findall(f".//{SVG_NS}circle")), 1)
        self.assertEqual(root.findall(f".//{SVG_NS}path"), [])
        self.assertIn("1.36", "".join(root.itertext()))
        self.assertIn("1 night ·", "".join(root.itertext()))

    def test_curve_labels_and_both_schemes(self):
        text = cc.svg(self.pts((27.5, 2.02), (32.5, 2.10), (42.5, 1.73)), 6, "2026-11-30 09:30")
        root = parse(text)
        self.assertEqual(len(root.findall(f".//{SVG_NS}path")), 1)
        self.assertEqual(len(root.findall(f".//{SVG_NS}circle")), 3)
        words = "".join(root.itertext())
        for want in ("2.02", "2.10", "1.73", "n=1", "6 nights", "drawn 2026-11-30 09:30",
                     "Outdoor temperature, night mean (°F)", "COP"):
            self.assertIn(want, words)
        self.assertIn("prefers-color-scheme: dark", text)
        self.assertIn("#2a78d6", text)
        self.assertIn("#3987e5", text)

    def test_axis_widens_for_cold_and_high_cop(self):
        root = parse(cc.svg(self.pts((-7.5, 1.1), (62.5, 4.8)), 2, "x"))
        labels = [t.text for t in root.iter(f"{SVG_NS}text")]
        self.assertIn("-10", labels)
        self.assertIn("70", labels)
        self.assertIn("5", labels)

    def test_chart_no_fit_note(self):
        text, summary = cc.chart(GAS[:2], "x")
        self.assertIn("Not enough gas nights", text)
        self.assertEqual(summary["bands"], [])

    def test_chart_end_to_end(self):
        nights = GAS + [rec("heat_pump", 33.0, 426.0, kwh=11.5), rec("heat_pump", 34.0, 410.0, kwh=10.8),
                        rec("heat_pump", 39.0, 342.0, kwh=11.3), rec("heat_pump", 54.0, 204.0, kwh=1.4)]
        text, s = cc.chart(nights, "2026-11-30 09:30")
        parse(text)
        self.assertEqual(s["nights"], 3)
        self.assertEqual([b["band_f"] for b in s["bands"]], [[30, 35], [35, 40]])
        self.assertEqual([b["nights"] for b in s["bands"]], [2, 1])
        self.assertAlmostEqual(s["ua_w_per_f"], 110.0, places=1)
        self.assertEqual(s["gains_w"], 1800)

    def test_write_replaces_whole(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "www" / "hvac_cop.svg"
            cc.write_atomic(p, "one")
            cc.write_atomic(p, "two")
            self.assertEqual(p.read_text(), "two")
            self.assertEqual(sorted(x.name for x in p.parent.iterdir()), ["hvac_cop.svg"])
            self.assertEqual(base.mode(p), "644")


class Install(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.s = base.Stage(Path(self._tmp.name))

    def tearDown(self):
        self._tmp.cleanup()

    def test_up_installs_dashboard_and_www(self):
        r = self.s.run("up")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        for rel in ("dashboards/hvac-cop.yaml", "packages/hvac_cop_chart.yaml", "asyla/hvac_cop_chart.py"):
            self.assertEqual((self.s.config / rel).read_bytes(), (APP / rel).read_bytes(), rel)
            self.assertEqual(base.mode(self.s.config / rel), "600", rel)
        self.assertTrue((self.s.config / "www").is_dir())
        self.assertIn("dashboards/ installed", r.stdout)
        r = self.s.run("verify")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("dashboards/ matches the repo", r.stdout)

    def test_config_names_the_installed_dashboard(self):
        cfg = (APP / "configuration.yaml").read_text()
        self.assertIn("filename: dashboards/hvac-cop.yaml", cfg)
        dash = (APP / "dashboards" / "hvac-cop.yaml").read_text()
        self.assertIn("/local/hvac_cop.svg?v=", dash)
        self.assertIn("input_datetime.hvac_cop_chart_drawn", dash)
        pkg = (APP / "packages" / "hvac_cop_chart.yaml").read_text()
        self.assertIn("hvac_cop_chart: python3 /config/asyla/hvac_cop_chart.py", pkg)
        self.assertEqual(cc.OUT, "/config/www/hvac_cop.svg")


@unittest.skipUnless(base.image_present(), f"needs docker and {base.IMAGE} (docker pull it)")
class InPinnedImage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory()
        s = base.Stage(Path(cls._tmp.name))
        r = s.run("up")
        assert r.returncode == 0, r.stdout + r.stderr
        cls.cfg = s.config
        import shutil
        shutil.rmtree(cls.cfg / ".storage")

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_check_config_accepts_it(self):
        import re
        r = base.in_image(self.cfg, "-m", "homeassistant", "--script", "check_config", "-c", "/config", "--info", "all")
        out = re.sub(r"\x1b\[[0-9;]*m", "", r.stdout + r.stderr)
        self.assertEqual(r.returncode, 0, out)
        self.assertNotRegex(out, r"Incorrect config|Failed config|Invalid config|Error", out)
        for want in ("hvac-cop:", "filename: dashboards/hvac-cop.yaml", "id: asyla_hvac_cop_chart",
                     "hvac_cop_chart: python3 /config/asyla/hvac_cop_chart.py", "hvac_cop_chart_drawn:"):
            self.assertIn(want, out)

    def test_script_loads_on_image_python(self):
        r = base.in_image(self.cfg, "/config/asyla/hvac_cop_chart.py", "--url", "http://127.0.0.1:9",
                          "--out", "/config/www/hvac_cop.svg")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("[ERROR] http://127.0.0.1:9", r.stderr)
        self.assertFalse((self.cfg / "www" / "hvac_cop.svg").exists())


if __name__ == "__main__":
    unittest.main(verbosity=1)
