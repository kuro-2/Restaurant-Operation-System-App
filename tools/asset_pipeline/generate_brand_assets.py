#!/usr/bin/env python3
"""
Brand asset pipeline (master plan §Asset pipeline).

Generates white-label raster assets (app icon, splash, menu hero shots, offer banners) for a brand with
Google's Gemini image model ("nano-banana" family), then post-processes them into every size the
Flutter apps and stores need.

  export GEMINI_API_KEY=...            # never commit this
  python tools/asset_pipeline/generate_brand_assets.py --brand pilot_brand            # dry run (prints prompts)
  python tools/asset_pipeline/generate_brand_assets.py --brand pilot_brand --execute  # calls the API

Inputs : white_label/brands/<brand>/brand.json  (name, palette, mascot, menu art keys)
Outputs: white_label/brands/<brand>/generated/<kind>/<name>@<size>.png  + manifest.json

The apps ship with vector art (design_system food SVGs + Pip mascot) so this step is optional; run it
when a brand wants photographic menu imagery. Every image is checked for minimum size and gets an
alt-text entry in the manifest (WCAG 1.1.1).
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MODEL = os.environ.get("GEMINI_IMAGE_MODEL", "gemini-3-pro-image-preview")  # nano-banana tier; override per account
ENDPOINT = "https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent"

ICON_SIZES = [1024, 512, 192, 180, 167, 152, 120, 96, 72, 48]
HERO_SIZES = [(1200, 900), (600, 450)]


def load_brand(brand: str) -> dict:
    path = ROOT / "white_label" / "brands" / brand / "brand.json"
    if not path.exists():
        sys.exit(f"brand config not found: {path}")
    return json.loads(path.read_text(encoding="utf-8"))


def build_jobs(cfg: dict) -> list[dict]:
    palette = ", ".join(f"{k} {v}" for k, v in cfg["palette"].items())
    style = cfg.get("art_direction", "flat, friendly, rounded vector illustration, warm lighting, no text")
    jobs = [
        {
            "kind": "icon",
            "name": "app_icon",
            "prompt": f"App icon for the quick-service restaurant brand '{cfg['name']}'. {cfg['mascot']['description']}. "
                      f"Centered, bold silhouette, solid {cfg['palette']['magenta']} background, {style}.",
            "alt": f"{cfg['name']} app icon showing {cfg['mascot']['name']}",
        },
        {
            "kind": "splash",
            "name": "splash",
            "prompt": f"Portrait splash illustration for '{cfg['name']}', {cfg['mascot']['description']} waving, "
                      f"lots of empty space at top for the logo. Palette: {palette}. {style}.",
            "alt": f"{cfg['mascot']['name']} waving hello",
        },
    ]
    for item in cfg.get("menu_art", []):
        jobs.append({
            "kind": "menu",
            "name": item["art_key"],
            "prompt": f"Appetizing hero shot of {item['description']} on a plain {cfg['palette']['ground']} background, "
                      f"45-degree angle, soft shadow, {style}.",
            "alt": item["description"],
        })
    for offer in cfg.get("offers", []):
        jobs.append({
            "kind": "offer",
            "name": offer["slug"],
            "prompt": f"Wide promotional banner art for '{offer['title']}': {offer['description']}. "
                      f"Leave the left 40% empty for text. Palette: {palette}. {style}.",
            "alt": offer["title"],
        })
    return jobs


def generate(job: dict, api_key: str) -> bytes:
    body = json.dumps({
        "contents": [{"parts": [{"text": job["prompt"]}]}],
        "generationConfig": {"responseModalities": ["IMAGE"]},
    }).encode()
    req = urllib.request.Request(
        ENDPOINT.format(model=MODEL),
        data=body,
        headers={"content-type": "application/json", "x-goog-api-key": api_key},
    )
    with urllib.request.urlopen(req, timeout=120) as res:  # noqa: S310 (fixed https endpoint)
        data = json.loads(res.read())
    for part in data["candidates"][0]["content"]["parts"]:
        if "inlineData" in part:
            return base64.b64decode(part["inlineData"]["data"])
    raise RuntimeError(f"no image returned for {job['name']}")


def resize_all(src: Path, job: dict, out_dir: Path) -> list[str]:
    try:
        from PIL import Image  # optional dependency: pip install pillow
    except ImportError:
        print("  (pillow not installed: skipping resize, original kept)")
        return [src.name]
    img = Image.open(src).convert("RGBA")
    if min(img.size) < 512:
        raise RuntimeError(f"{job['name']}: generated image too small {img.size}")
    written = []
    sizes = [(s, s) for s in ICON_SIZES] if job["kind"] == "icon" else HERO_SIZES
    for w, h in sizes:
        name = f"{job['name']}@{w}x{h}.png"
        img.resize((w, h), Image.LANCZOS).save(out_dir / name, optimize=True)
        written.append(name)
    return written


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--brand", default="pilot_brand")
    ap.add_argument("--execute", action="store_true", help="call the Gemini API (default: dry run)")
    ap.add_argument("--only", help="comma-separated kinds: icon,splash,menu,offer")
    args = ap.parse_args()

    cfg = load_brand(args.brand)
    jobs = build_jobs(cfg)
    if args.only:
        kinds = set(args.only.split(","))
        jobs = [j for j in jobs if j["kind"] in kinds]

    out_root = ROOT / "white_label" / "brands" / args.brand / "generated"
    manifest = []
    api_key = os.environ.get("GEMINI_API_KEY")
    if args.execute and not api_key:
        sys.exit("GEMINI_API_KEY is not set")

    for job in jobs:
        print(f"[{job['kind']}] {job['name']}\n  prompt: {job['prompt']}")
        entry = {"kind": job["kind"], "name": job["name"], "alt": job["alt"], "files": []}
        if args.execute:
            out_dir = out_root / job["kind"]
            out_dir.mkdir(parents=True, exist_ok=True)
            src = out_dir / f"{job['name']}_source.png"
            src.write_bytes(generate(job, api_key))
            entry["files"] = resize_all(src, job, out_dir)
        manifest.append(entry)

    if args.execute:
        (out_root / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
        print(f"wrote {out_root / 'manifest.json'}")
    else:
        print(f"\nDry run: {len(jobs)} assets planned. Re-run with --execute and GEMINI_API_KEY to generate.")


if __name__ == "__main__":
    main()
