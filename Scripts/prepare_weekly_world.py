"""Generate WeeklyWorld.json from a local Natural Earth 1:50m Admin 0 Countries file.

Public domain, v5.1.2
https://raw.githubusercontent.com/nvkelso/natural-earth-vector/v5.1.2/geojson/ne_50m_admin_0_countries.geojson
Usage: python3 Scripts/prepare_weekly_world.py ne_50m_admin_0_countries.geojson
"""
import hashlib
import json
from pathlib import Path
import re
import sys

SHA256 = "3e458fc036ad0a66411f2c1e6cac49c5d7bfb81cb1123bc513b22511a2b7fdeb"
OUTPUT = Path(__file__).resolve().parents[1] / "PLADashboard/Resources/WeeklyWorld.json"


def project(ring):
    # This release already splits polygons at ±180°. Reject any world-spanning edge.
    if ring[0] != ring[-1] or any(abs(a[0] - b[0]) > 180 for a, b in zip(ring, ring[1:])):
        raise ValueError("Unclosed or unsplit antimeridian ring")
    # Quantize to the same grid on both sides of shared borders. Retain tiny islands.
    for precision in (5, 7, 9):
        points = []
        for lon, lat in ring[:-1]:
            point = round((lon + 180) / 360, precision), round((90 - lat) / 180, precision)
            if not points or points[-1] != point:
                points.append(point)
        if points and points[0] == points[-1]:
            points.pop()
        if len(set(points)) >= 3:
            return points
    raise ValueError("Degenerate ring")


def generate(source):
    raw = source.read_bytes()
    if hashlib.sha256(raw).hexdigest() != SHA256:
        raise ValueError("Expected Natural Earth v5.1.2 GeoJSON")
    result = {}
    for feature in json.loads(raw)["features"]:
        code = feature["properties"]["ISO_A2_EH"]
        if not re.fullmatch("[A-Z]{2}", code):
            continue
        geometry = feature["geometry"]
        polygons = geometry["coordinates"]
        if geometry["type"] == "Polygon":
            polygons = [polygons]
        elif geometry["type"] != "MultiPolygon":
            raise ValueError(geometry["type"])
        for polygon in polygons:
            result.setdefault(code, []).extend(project(ring) for ring in polygon)
    OUTPUT.write_text(json.dumps(result, sort_keys=True, separators=(",", ":")) + "\n")
    print(len(result), "regions,", sum(map(len, result.values())), "rings")


if __name__ == "__main__":
    generate(Path(sys.argv[1]))
