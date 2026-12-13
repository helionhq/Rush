#!/usr/bin/env python3
"""Generate all 7 Rush 3D vehicle models (.obj + .mtl) and model_metadata.json."""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools.models_gen.car_hypercar import build_car_hypercar
from tools.models_gen.car_m5 import build_car_m5
from tools.models_gen.car_suv import build_car_suv
from tools.models_gen.traffic_cars import build_all_traffic


def main() -> None:
    out_dir = Path("Rush/Resources/Models")
    out_dir.mkdir(parents=True, exist_ok=True)

    metadata: dict[str, dict] = {}
    metadata["car_m5"] = build_car_m5(out_dir)
    metadata["car_hypercar"] = build_car_hypercar(out_dir)
    metadata["car_suv"] = build_car_suv(out_dir)
    metadata.update(build_all_traffic(out_dir))

    # Normalize dimensions schema to simple {length, width, height} floats for Swift Codable!
    clean_meta: dict[str, dict] = {}
    for name, info in metadata.items():
        dims = info.get("dimensions", {})
        clean_meta[name] = {
            "dimensions": {
                "length": float(dims.get("length", 4.8)),
                "width": float(dims.get("width", 1.95)),
                "height": float(dims.get("height", 1.4)),
            },
            "wheels": info.get("wheels", {}),
            "exhaust_tips": info.get("exhaust_tips", []),
            "triangle_count": int(info.get("triangle_count", 0)),
        }

    meta_path = out_dir / "model_metadata.json"
    meta_path.write_text(json.dumps(clean_meta, indent=2) + "\n", encoding="utf-8")

    print("\n=== Rush 3D Vehicle Models Generated ===")
    for name, m in clean_meta.items():
        d = m["dimensions"]
        print(
            f"  {name:15s} | {m['triangle_count']:6d} tris | "
            f"{d['length']:.2f}m L x {d['width']:.2f}m W x {d['height']:.2f}m H | "
            f"{len(m['exhaust_tips'])} exhaust tips"
        )
    print(f"Wrote {meta_path}")


if __name__ == "__main__":
    main()
