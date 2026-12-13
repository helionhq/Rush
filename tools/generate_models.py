#!/usr/bin/env python3
"""Generate all 7 Rush 3D vehicle models (.obj + .mtl) and model_metadata.json atomically."""

from __future__ import annotations

import json
import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from tools.models_gen.car_hypercar import build_car_hypercar
from tools.models_gen.car_megacar import build_car_megacar
from tools.models_gen.car_raptor import build_car_raptor
from tools.models_gen.traffic_cars import build_all_traffic


def main() -> None:
    out_dir = Path("Rush/Resources/Models")
    out_dir.parent.mkdir(parents=True, exist_ok=True)

    # Stage all outputs in a sibling temp directory; publish atomically only after full success.
    staging_dir = Path(tempfile.mkdtemp(prefix=".models_staging_", dir=out_dir.parent))
    backup_dir: Path | None = None
    try:
        metadata: dict[str, dict] = {}
        metadata["car_raptor"] = build_car_raptor(staging_dir)
        metadata["car_hypercar"] = build_car_hypercar(staging_dir)
        metadata["car_megacar"] = build_car_megacar(staging_dir)
        metadata.update(build_all_traffic(staging_dir))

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

        meta_path = staging_dir / "model_metadata.json"
        meta_path.write_text(json.dumps(clean_meta, indent=2) + "\n", encoding="utf-8")

        # Verify every expected asset exists in staging before replacing bundled models
        for name in clean_meta:
            for ext in (".obj", ".mtl"):
                asset = staging_dir / f"{name}{ext}"
                if not asset.is_file() or asset.stat().st_size == 0:
                    raise RuntimeError(f"Staging verification failed: missing or empty {asset}")

        if out_dir.exists():
            backup_dir = out_dir.parent / f".models_backup_{staging_dir.name}"
            out_dir.rename(backup_dir)
        try:
            staging_dir.rename(out_dir)
        except Exception:
            if backup_dir is not None and backup_dir.exists() and not out_dir.exists():
                backup_dir.rename(out_dir)
            raise
        if backup_dir is not None and backup_dir.exists():
            shutil.rmtree(backup_dir, ignore_errors=True)
    except Exception:
        shutil.rmtree(staging_dir, ignore_errors=True)
        raise

    print("\n=== Rush 3D Vehicle Models Generated ===")
    for name, m in clean_meta.items():
        d = m["dimensions"]
        print(
            f"  {name:15s} | {m['triangle_count']:6d} tris | "
            f"{d['length']:.2f}m L x {d['width']:.2f}m W x {d['height']:.2f}m H | "
            f"{len(m['exhaust_tips'])} exhaust tips"
        )
    print(f"Published atomically -> {out_dir / 'model_metadata.json'}")


if __name__ == "__main__":
    main()
