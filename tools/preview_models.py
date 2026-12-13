#!/usr/bin/env python3
"""Render clean shaded multi-angle 3D preview sheets of OBJ+MTL models using numpy + PIL."""

from __future__ import annotations

import math
import os
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw


def load_mtl(mtl_path: Path) -> dict[str, dict]:
    mats: dict[str, dict] = {}
    current = None
    if not mtl_path.exists():
        return mats
    for raw in mtl_path.read_text(encoding="utf-8", errors="ignore").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        key = parts[0]
        if key == "newmtl" and len(parts) > 1:
            current = parts[1]
            mats[current] = {
                "Kd": np.array([0.7, 0.7, 0.75], dtype=np.float32),
                "Ks": np.array([0.4, 0.4, 0.4], dtype=np.float32),
                "Ke": np.array([0.0, 0.0, 0.0], dtype=np.float32),
                "Ns": 64.0,
            }
        elif current is not None:
            if key in ("Kd", "Ks", "Ke") and len(parts) >= 4:
                mats[current][key] = np.array([float(parts[1]), float(parts[2]), float(parts[3])], dtype=np.float32)
            elif key == "Ns" and len(parts) >= 2:
                mats[current]["Ns"] = float(parts[1])
    return mats


def load_obj(obj_path: Path):
    verts = []
    faces = []
    face_mats = []
    cur_mat = "default"
    mtl_file = None

    for raw in obj_path.read_text(encoding="utf-8", errors="ignore").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        key = parts[0]
        if key == "mtllib" and len(parts) > 1:
            mtl_file = obj_path.parent / parts[1]
        elif key == "usemtl" and len(parts) > 1:
            cur_mat = parts[1]
        elif key == "v" and len(parts) >= 4:
            verts.append((float(parts[1]), float(parts[2]), float(parts[3])))
        elif key == "f" and len(parts) >= 4:
            idx = []
            for p in parts[1:]:
                vi = int(p.split("/")[0])
                if vi < 0:
                    vi = len(verts) + vi
                else:
                    vi -= 1
                idx.append(vi)
            for i in range(1, len(idx) - 1):
                faces.append((idx[0], idx[i], idx[i + 1]))
                face_mats.append(cur_mat)

    mats = load_mtl(mtl_file) if mtl_file else {}
    return np.array(verts, dtype=np.float32), np.array(faces, dtype=np.int32), face_mats, mats


def look_at(eye: np.ndarray, target: np.ndarray, up: np.ndarray) -> np.ndarray:
    f = target - eye
    f = f / np.linalg.norm(f)
    r = np.cross(f, up)
    r = r / np.linalg.norm(r)
    u = np.cross(r, f)
    m = np.eye(4, dtype=np.float32)
    m[0, :3] = r
    m[1, :3] = u
    m[2, :3] = -f
    m[0, 3] = -np.dot(r, eye)
    m[1, 3] = -np.dot(u, eye)
    m[2, 3] = np.dot(f, eye)
    return m


def render_view(
    verts: np.ndarray,
    faces: np.ndarray,
    face_mats: list[str],
    mats: dict[str, dict],
    eye: np.ndarray,
    target: np.ndarray,
    width: int = 560,
    height: int = 380,
    fov_deg: float = 36.0,
) -> Image.Image:
    view = look_at(eye, target, np.array([0.0, 1.0, 0.0], dtype=np.float32))
    v_h = np.hstack([verts, np.ones((len(verts), 1), dtype=np.float32)])
    v_cam = (view @ v_h.T).T[:, :3]

    # World-space triangle geometry for shading
    v0 = verts[faces[:, 0]]
    v1 = verts[faces[:, 1]]
    v2 = verts[faces[:, 2]]
    e1 = v1 - v0
    e2 = v2 - v0
    fn = np.cross(e1, e2)
    norms = np.linalg.norm(fn, axis=1, keepdims=True)
    valid = (norms[:, 0] > 1e-8)
    fn = np.divide(fn, np.maximum(norms, 1e-8))

    # Backface check in world space (also highlight inverted normals if any)
    centers = (v0 + v1 + v2) / 3.0
    view_dir = eye[None, :] - centers
    view_dir /= np.maximum(np.linalg.norm(view_dir, axis=1, keepdims=True), 1e-8)
    ndotv = np.sum(fn * view_dir, axis=1)

    # Lighting: warm sunset key + cool sky fill + ground bounce
    light_dir = np.array([0.55, 0.72, 0.42], dtype=np.float32)
    light_dir /= np.linalg.norm(light_dir)
    fill_dir = np.array([-0.6, 0.45, -0.65], dtype=np.float32)
    fill_dir /= np.linalg.norm(fill_dir)

    half_vec = light_dir[None, :] + view_dir
    half_vec /= np.maximum(np.linalg.norm(half_vec, axis=1, keepdims=True), 1e-8)

    # Project
    aspect = width / float(height)
    f_len = 1.0 / math.tan(math.radians(fov_deg) * 0.5)
    z_cam = -v_cam[:, 2]
    z_safe = np.maximum(z_cam, 0.05)
    x_ndc = (v_cam[:, 0] * (f_len / aspect)) / z_safe
    y_ndc = (v_cam[:, 1] * f_len) / z_safe
    x_px = (x_ndc * 0.5 + 0.5) * width
    y_px = (0.5 - y_ndc * 0.5) * height

    # Background studio gradient
    grad = np.linspace(0.11, 0.21, height, dtype=np.float32)[:, None, None]
    img = np.zeros((height, width, 3), dtype=np.float32)
    img[:, :, 0] = grad[:, :, 0] * 0.95
    img[:, :, 1] = grad[:, :, 0] * 1.02
    img[:, :, 2] = grad[:, :, 0] * 1.18

    # Painter's sort back-to-front (very fast with PIL polygon rasterization!)
    tri_z = (z_cam[faces[:, 0]] + z_cam[faces[:, 1]] + z_cam[faces[:, 2]]) / 3.0
    keep = valid & (tri_z > 0.1) & (ndotv > -0.02)
    idxs = np.where(keep)[0]
    order = idxs[np.argsort(-tri_z[idxs])]

    pil_img = Image.fromarray((np.clip(img, 0, 1) * 255).astype(np.uint8))
    draw = ImageDraw.Draw(pil_img)

    default_mat = {
        "Kd": np.array([0.7, 0.7, 0.75], dtype=np.float32),
        "Ks": np.array([0.4, 0.4, 0.4], dtype=np.float32),
        "Ke": np.array([0.0, 0.0, 0.0], dtype=np.float32),
        "Ns": 64.0,
    }

    for fi in order:
        n = fn[fi]
        mat = mats.get(face_mats[fi], default_mat)
        kd = mat["Kd"]
        ks = mat["Ks"]
        ke = mat["Ke"]
        ns = min(max(mat["Ns"], 8.0), 160.0)

        ndotl = max(0.0, float(np.dot(n, light_dir)))
        ndotfill = max(0.0, float(np.dot(n, fill_dir)))
        hemi = 0.5 * (float(n[1]) + 1.0)
        amb = kd * (0.22 + 0.24 * hemi)
        diff = kd * (0.85 * ndotl + 0.28 * ndotfill)
        spec_pow = max(0.0, float(np.dot(n, half_vec[fi]))) ** (ns * 0.45)
        spec = ks * (0.65 * spec_pow)
        col = np.clip(amb + diff + spec + ke * 1.1, 0.0, 1.0)

        a, b, c = faces[fi]
        poly = [
            (float(x_px[a]), float(y_px[a])),
            (float(x_px[b]), float(y_px[b])),
            (float(x_px[c]), float(y_px[c])),
        ]
        rgb = (int(col[0] * 255), int(col[1] * 255), int(col[2] * 255))
        draw.polygon(poly, fill=rgb)

    return pil_img


def render_sheet(obj_path: Path, out_path: Path) -> None:
    verts, faces, face_mats, mats = load_obj(obj_path)
    vmin = verts.min(axis=0)
    vmax = verts.max(axis=0)
    center = (vmin + vmax) * 0.5
    extent = vmax - vmin
    dist = float(np.linalg.norm(extent)) * 1.15

    # Remember: -Z is front, +Z is rear!
    views = [
        ("REAR 3/4 (Gameplay View)", center + np.array([dist * 0.58, dist * 0.34, dist * 0.88], dtype=np.float32)),
        ("FRONT 3/4", center + np.array([dist * 0.68, dist * 0.32, -dist * 0.82], dtype=np.float32)),
        ("SIDE PROFILE", center + np.array([dist * 1.15, dist * 0.16, 0.0], dtype=np.float32)),
        ("TOP / REAR", center + np.array([0.01, dist * 1.05, dist * 0.55], dtype=np.float32)),
    ]

    w, h = 560, 380
    sheet = Image.new("RGB", (w * 2, h * 2), (24, 26, 32))
    draw = ImageDraw.Draw(sheet)

    for idx, (label, eye) in enumerate(views):
        panel = render_view(verts, faces, face_mats, mats, eye, center, width=w, height=h)
        pdraw = ImageDraw.Draw(panel)
        pdraw.rectangle([10, 10, 265, 36], fill=(15, 17, 22))
        pdraw.text((18, 16), f"{obj_path.stem} | {label}", fill=(235, 240, 250))
        x0 = (idx % 2) * w
        y0 = (idx // 2) * h
        sheet.paste(panel, (x0, y0))

    out_path.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(out_path)
    print(f"Rendered preview -> {out_path} ({len(faces)} tris, size={extent.round(2)})")


def main() -> None:
    models_dir = Path("Rush/Resources/Models")
    out_dir = Path("tools/previews")
    objs = sorted(models_dir.glob("*.obj"))
    if not objs:
        print("No .obj files found in", models_dir)
        sys.exit(1)
    for obj in objs:
        render_sheet(obj, out_dir / f"{obj.stem}_preview.png")


if __name__ == "__main__":
    main()
