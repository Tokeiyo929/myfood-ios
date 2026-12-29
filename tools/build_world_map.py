"""Rebuild the bundled GeoJSON from Natural Earth v5.1.2 (public domain).

Python 3.12, shapely==2.1.2. Run from the repository root with the downloaded
https://raw.githubusercontent.com/nvkelso/natural-earth-vector/v5.1.2/geojson/ne_50m_admin_0_countries.geojson
as the sole argument. No network access is needed by the app.
"""
import hashlib
import json
import sys
from pathlib import Path

import shapely as geo


source = Path(sys.argv[1]).read_bytes()
if hashlib.sha256(source).hexdigest() != "3e458fc036ad0a66411f2c1e6cac49c5d7bfb81cb1123bc513b22511a2b7fdeb":
    raise ValueError("Expected Natural Earth 50m admin 0 countries v5.1.2")

merge = {"HKG": "CHN", "MAC": "CHN", "TWN": "CHN", "CYN": "CYP",
         "SOL": "SOM", "IOA": "AUS", "ATC": "AUS"}
labels = {"CHN": "中国", "KOR": "韩国", "PRK": "朝鲜", "BIH": "波黑",
          "ARE": "阿联酋", "COD": "刚果（金）", "COG": "刚果（布）"}
parts = {}
properties = {}
for feature in json.loads(source)["features"]:
    p = feature["properties"]
    code = p["ADM0_A3"]
    if code == "KAS":  # Glacier without a country code
        continue
    parts.setdefault(merge.get(code, code), []).append(geo.from_geojson(json.dumps(feature["geometry"])))
    if code not in merge:
        name = labels.get(code, p["NAME_ZH"])
        aliases = {p[k] for k in ("NAME_ZH", "NAME_EN", "ADMIN", "ISO_A2_EH", "ISO_A3_EH")}
        properties[code] = {"name": name, "aliases": sorted(aliases - {name, "-99", None})}

# Simplify shared borders together to avoid slivers between neighboring polygons.
codes = sorted(parts)
shapes = [geo.union_all(parts[code]) for code in codes]
shapes = geo.set_precision(geo.coverage_simplify(shapes, 0.095), 0.001)
assert geo.coverage_is_valid(shapes) and all(geo.is_valid(shapes)) and not any(geo.is_empty(shapes))
assert len(set(p["name"] for p in properties.values())) == len(codes)
features = [{"type": "Feature", "properties": properties[code],
             "geometry": json.loads(geo.to_geojson(shape))}
            for code, shape in zip(codes, shapes)]
output = Path("ios/App/App/world.geojson.json")
output.write_bytes(json.dumps({"type": "FeatureCollection", "features": features},
                              ensure_ascii=False, separators=(",", ":")).encode() + b"\n")
print(len(features), "countries and regions,", output.stat().st_size, "bytes")
