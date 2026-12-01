#!/usr/bin/env python3
"""Generate Plozz app icons and tvOS Top Shelf images.

The Default exports live in tools/brand. Classic uses the existing pixel TV
and its original gradient and parallax treatment. Render on macOS with
the dependencies in tools/brand/requirements.txt.

Run from the repo root:  python3 tools/generate_brand_assets.py
"""
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from copy import deepcopy
from functools import partial
from pathlib import Path

import cairosvg
import numpy as np
import resvg_py
from PIL import Image, PngImagePlugin

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOGO_SVG = os.path.join(REPO, "App/Resources/Assets.xcassets/PlozzLogo.imageset/plozz_logo.svg")
BRAND = os.path.join(REPO, "App/Resources/Assets.xcassets/App Icon & Top Shelf Image.brandassets")
IOS_ICON = os.path.join(
    REPO,
    "App/PlozziOS/Assets.xcassets/AppIcon.appiconset/PlozzAppIcon.png",
)
IOS_LOGO_SVG = os.path.join(
    REPO,
    "App/PlozziOS/Assets.xcassets/PlozzLogo.imageset/plozz_logo.svg",
)
ART = Path(__file__).with_name("brand")
ALTERNATE_WORDMARKS = ("Legible", "Filled")
IN_APP = Path(REPO) / "Sources/CoreUI/Resources/BrandAssets.xcassets"
SVG = "{http://www.w3.org/2000/svg}"
ET.register_namespace("", SVG[1:-1])
ET.register_namespace("xlink", "http://www.w3.org/1999/xlink")

# Brand background: a smooth, premium radial gradient. The surface is a dark
# off-black grey with a subtle (~5%) glow of Plozz's brand light blue
# (#00A4DC, matching ThemePalette.brandBlue) blooming from the centre and
# fading to the flat dark base at the corners. There is deliberately NO pixel
# texture — the previous pixel-art "static" background is gone and must not be
# reintroduced (see the module docstring).
BASE_GRAY = (28, 28, 30)     # off-black dark grey base (#1C1C1E)
ACCENT_BLUE = (0, 164, 220)  # brand "light blue" (#00A4DC) — the radial glow hue
GLOW_STRENGTH = 0.09         # peak blend toward ACCENT_BLUE at the centre

# Logo size as a fraction of the shorter side. Bumped ~15% larger than the
# prior 0.688 so the TV mark reads bigger on the tvOS home row.
ICON_LOGO_FRAC = 0.79
TOPSHELF_LOGO_FRAC = 0.635
LAUNCHER_FOREGROUND_SCALE = 0.825


def render_logo(px: int) -> Image.Image:
    """Rasterise the logo SVG to a square RGBA image of side `px`."""
    png = cairosvg.svg2png(url=LOGO_SVG, output_width=px, output_height=px)
    return Image.open(io.BytesIO(png)).convert("RGBA")


def radial_background(w: int, h: int) -> Image.Image:
    """A smooth radial gradient: dark off-black grey with a faint brand-blue glow.

    The centre blends ``GLOW_STRENGTH`` (~5%) toward ``ACCENT_BLUE`` and falls off
    smoothly (raised-cosine) to the flat ``BASE_GRAY`` at the corners, giving a
    subtle, premium depth with no banding and — deliberately — no pixel texture.
    """
    base = np.array(BASE_GRAY, np.float32)
    accent = np.array(ACCENT_BLUE, np.float32)

    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    cx, cy = (w - 1) / 2.0, (h - 1) / 2.0
    dx = (xx - cx) / max(cx, 1.0)
    dy = (yy - cy) / max(cy, 1.0)
    r = np.clip(np.sqrt(dx * dx + dy * dy) / np.sqrt(2.0), 0.0, 1.0)
    glow = 0.5 * (1.0 + np.cos(np.pi * r))          # 1 at centre -> 0 at corners

    rgb = base + GLOW_STRENGTH * glow[..., None] * (accent - base)
    out = np.clip(rgb, 0, 255).astype(np.uint8)
    alpha = np.full((h, w, 1), 255, dtype=np.uint8)
    return Image.fromarray(np.concatenate([out, alpha], axis=2), "RGBA")


def centered_logo(w: int, h: int, logo_frac: float) -> Image.Image:
    """Logo scaled to `logo_frac` of the shorter side, centered, transparent bg."""
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    side = int(min(w, h) * logo_frac)
    logo = render_logo(side)
    img.alpha_composite(logo, ((w - side) // 2, (h - side) // 2))
    return img


def save_png(img: Image.Image, *path_parts):
    out = os.path.join(BRAND, *path_parts)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    img.save(out)
    print("wrote", os.path.relpath(out, REPO), img.size)


def save_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f, indent=2)
        f.write("\n")


def icon_layers(w: int, h: int):
    """Return (front, middle, back) layers, ordered to match layer_names.

    The Back is the radial-gradient background, and both the Middle and Front
    parallax layers are the same colour logo (no white tile), so the Apple TV's
    focus parallax gives the logo subtle depth.
    """
    back = radial_background(w, h)
    logo = centered_logo(w, h, logo_frac=ICON_LOGO_FRAC)
    return logo.copy(), logo.copy(), back


def write_imagestack(stack_name, base_w, base_h, scales, render_layers, layer_names):
    save_json(os.path.join(BRAND, stack_name, "Contents.json"), {
        "info": {"author": "xcode", "version": 1},
        "layers": [{"filename": f"{n}.imagestacklayer"} for n in layer_names],
    })
    rendered = {s: render_layers(base_w * s, base_h * s) for s in scales}
    multi = len(scales) > 1
    for idx, name in enumerate(layer_names):
        layer_rel = os.path.join(stack_name, f"{name}.imagestacklayer")
        save_json(os.path.join(BRAND, layer_rel, "Contents.json"),
                  {"info": {"author": "xcode", "version": 1}})
        images = []
        for s in scales:
            fname = f"{name.lower()}@{s}x.png"
            save_png(rendered[s][idx], layer_rel, "Content.imageset", fname)
            entry = {"filename": fname, "idiom": "tv"}
            if multi:
                entry["scale"] = f"{s}x"
            images.append(entry)
        save_json(os.path.join(BRAND, layer_rel, "Content.imageset", "Contents.json"),
                  {"images": images, "info": {"author": "xcode", "version": 1}})


def write_top_shelf(name: str, w: int, h: int, file_prefix: str, wordmark):
    """Write a 2-scale Top Shelf imageset (radial-gradient banner + centered logo)."""
    images = []
    for s in (1, 2):
        bg = wordmark_background(w * s, h * s)
        bg.alpha_composite(wordmark_layer(bg.size, wordmark, TOPSHELF_LOGO_FRAC))
        fname = f"{file_prefix}@{s}x.png"
        save_png(bg, f"{name}.imageset", fname)
        images.append({"filename": fname, "idiom": "tv", "scale": f"{s}x"})
    save_json(os.path.join(BRAND, f"{name}.imageset", "Contents.json"),
              {"images": images, "info": {"author": "xcode", "version": 1}})


def wordmark_background(w, h):
    gradient = Image.radial_gradient("L").resize((w, h))
    return Image.merge("RGB", (gradient,) * 3).point(lambda x: round(26 - 5 * x / 255)).convert("RGBA")


def wordmark_layer(size, wordmark, fraction):
    img = Image.new("RGBA", size)
    height = round(size[1] * fraction)
    logo = wordmark.resize((round(height * wordmark.width / wordmark.height), height), Image.Resampling.LANCZOS)
    img.alpha_composite(logo, ((img.width - logo.width) // 2, (img.height - height) // 2))
    return img


def write_image(catalog, name, image, **png_options):
    directory = catalog / f"{name}.imageset"
    save_json(directory / "Contents.json", {
        "images": [{"filename": "art.png", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
    })
    image.save(directory / "art.png", **png_options)


def render_svg(root, box, scale=1):
    x, y, w, h = box
    root = deepcopy(root)
    root.attrib.update(width=str(w * scale), height=str(h * scale), viewBox=f"{x} {y} {w} {h}")
    rect = root.find(SVG + "rect")
    if rect is not None:
        root.remove(rect)
    if root.find(".//" + SVG + "filter") is not None:
        # sips paints the pastel wordmark's masked stroke without its blur.
        png = resvg_py.svg_to_bytes(svg_string=ET.tostring(root, encoding="unicode"),
                                    skip_system_fonts=True)
        with Image.open(io.BytesIO(png)) as image:
            return image.convert("RGBA")
    with tempfile.TemporaryDirectory() as tmp:
        src, out = Path(tmp) / "art.svg", Path(tmp) / "art.png"
        ET.ElementTree(root).write(src, encoding="utf-8")
        subprocess.run(["sips", "-s", "format", "png", str(src), "--out", str(out)],
                       check=True, stdout=subprocess.DEVNULL)
        with Image.open(out) as image:
            return image.convert("RGBA")


def write_in_app_art():
    save_json(IN_APP / "Contents.json", {"info": {"author": "xcode", "version": 1}})
    cobalt = ET.parse(ART / "wordmark-cobalt.svg").getroot()
    word_box = (146, 274, 732, 476)
    pastel = render_svg(ET.parse(ART / "wordmark-pastel.svg").getroot(), word_box, scale=2)
    write_image(IN_APP, "BrandWordmarkPastel", pastel.resize(word_box[2:], Image.Resampling.LANCZOS))
    write_image(IN_APP, "BrandWordmarkCobalt", render_svg(cobalt, word_box))
    for pose in ["neutral", "wink", "delight", "surprised", "sad",
                 "tv-neutral", "tv-wink", "tv-delight", "tv-surprised", "tv-sad"]:
        face = ET.parse(ART / f"{pose}.svg").getroot()
        # All poses share one crop so eyes and mouth don't jump during crossfades.
        box = (0, 0, 1024, 1024) if pose.startswith("tv-") else (312, 330, 400, 400)
        name = "Brand" + "".join(part.capitalize() for part in pose.split("-"))
        write_image(IN_APP, name + "Pastel", render_svg(face, box))
        paints = list(cobalt.iter(SVG + "linearGradient"))
        for i, gradient in enumerate(face.iter(SVG + "linearGradient")):
            paint = paints[i % len(paints)]
            gradient[:] = deepcopy(list(paint))
        layers = cobalt.findall(SVG + "use")
        for i, layer in enumerate(face.findall(SVG + "use")):
            paint = layers[i % len(layers)]
            layer.set("fill-opacity", paint.get("fill-opacity", "1"))
        write_image(IN_APP, name + "Cobalt", render_svg(face, box))
    return pastel


def write_alternate_wordmark(label):
    source = ET.parse(ART / f"wordmark-{label.lower()}.svg").getroot()
    box = (0, 0, 1024, 1024)
    pastel = render_svg(source, box)
    bounds = pastel.getchannel("A").getbbox()
    if not bounds:
        raise ValueError(f"{label} wordmark rendered empty")
    pastel = pastel.crop(bounds)
    write_image(IN_APP, f"Brand{label}WordmarkPastel", pastel)
    # Keep the new letter silhouettes, but paint them with the existing light-theme finish.
    cobalt = ET.parse(ART / "wordmark-cobalt.svg").getroot()
    shape = cobalt.find(".//" + SVG + "path")
    shape.set("d", " ".join(path.attrib["d"] for path in source.iter(SVG + "path")))
    shape.set("fill-rule", "evenodd")
    write_image(IN_APP, f"Brand{label}WordmarkCobalt", render_svg(cobalt, box).crop(bounds))
    return pastel


def write_mobile_launcher(tile_path, label, source):
    with Image.open(ART / source) as launcher:
        # iOS masks opaque launcher assets. Settings uses the exported icon silhouette.
        tile = Image.new("RGB", launcher.size, (21, 21, 21))
        tile.paste(launcher.convert("RGB"), mask=launcher.getchannel("A"))
        if "srgb" in launcher.info:
            metadata = PngImagePlugin.PngInfo()
            metadata.add(b"sRGB", bytes([launcher.info["srgb"]]))
            color = {"pnginfo": metadata}
        else:
            color = {"icc_profile": launcher.info["icc_profile"]}
        tile.save(tile_path, **color)
        write_image(tile_path.parent.parent, "BrandPreview" + label,
                    launcher.resize((240, 240), Image.Resampling.LANCZOS), **color)


def write_mobile_icons(primary, mascot, classic):
    write_mobile_launcher(primary, "Default", "launcher.png")
    for label in ALTERNATE_WORDMARKS:
        alternate = primary.parent.with_name(label + ".appiconset")
        alternate.mkdir(exist_ok=True)
        shutil.copyfile(primary.with_name("Contents.json"), alternate / "Contents.json")
        write_mobile_launcher(alternate / primary.name, label, f"launcher-{label.lower()}.png")
    with Image.open(ART / "launcher.png") as launcher:
        mask = launcher.getchannel("A")
        for label, icon in [("Mascot", mascot), ("Classic", classic)]:
            preview = icon.convert("RGBA")
            preview.putalpha(mask)
            write_image(primary.parent.parent, "BrandPreview" + label,
                        preview.resize((240, 240), Image.Resampling.LANCZOS))


def sync_ios_logo():
    """Keep the in-app iOS logo identical to the canonical tvOS source."""
    os.makedirs(os.path.dirname(IOS_LOGO_SVG), exist_ok=True)
    shutil.copyfile(LOGO_SVG, IOS_LOGO_SVG)
    print("wrote", os.path.relpath(IOS_LOGO_SVG, REPO))


def main():
    if not os.path.exists(LOGO_SVG):
        sys.exit(f"logo not found: {LOGO_SVG}")
    os.makedirs(BRAND, exist_ok=True)
    sync_ios_logo()

    save_json(os.path.join(BRAND, "Contents.json"), {
        "assets": [
            {"filename": "App Icon - App Store.imagestack", "idiom": "tv",
             "role": "primary-app-icon", "size": "1280x768"},
            {"filename": "App Icon.imagestack", "idiom": "tv",
             "role": "primary-app-icon", "size": "400x240"},
            {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv",
             "role": "top-shelf-image-wide", "size": "2320x720"},
            {"filename": "Top Shelf Image.imageset", "idiom": "tv",
             "role": "top-shelf-image", "size": "1920x720"},
        ],
        "info": {"author": "xcode", "version": 1},
    })

    wordmark = write_in_app_art()
    def default_layers(w, h):
        return wordmark_layer((w, h), wordmark, 0.66 * LAUNCHER_FOREGROUND_SCALE), wordmark_background(w, h)

    def alternate_layers(art, w, h):
        # Match Default's width so all lettering keeps the same TV safe area.
        fraction = 0.66 * LAUNCHER_FOREGROUND_SCALE * (wordmark.width / wordmark.height) / (art.width / art.height)
        return wordmark_layer((w, h), art, fraction), wordmark_background(w, h)

    mascot = Image.open(IN_APP / "BrandTvNeutralPastel.imageset/art.png").convert("RGBA")
    root = ET.parse(ART / "tv-neutral.svg").getroot()
    for layer in root.findall(SVG + "use"):
        root.remove(layer)
    backdrop = Image.open(io.BytesIO(cairosvg.svg2png(bytestring=ET.tostring(root)))).convert("RGBA")
    def mascot_layers(w, h):
        return wordmark_layer((w, h), mascot, LAUNCHER_FOREGROUND_SCALE), backdrop.resize((w, h), Image.Resampling.LANCZOS)

    tv_catalog = Path(BRAND).parent
    alternates = {label: partial(alternate_layers, write_alternate_wordmark(label)) for label in ALTERNATE_WORDMARKS}
    for label, render in alternates.items():
        write_imagestack(tv_catalog / f"{label}.imagestack", 400, 240, (1, 2), render, ["Front", "Back"])
    write_imagestack(tv_catalog / "Classic.imagestack", 400, 240, (1, 2), icon_layers, ["Front", "Middle", "Back"])
    write_imagestack(tv_catalog / "Mascot.imagestack", 400, 240, (1, 2), mascot_layers, ["Front", "Back"])
    write_imagestack("App Icon.imagestack", 400, 240, (1, 2), default_layers, ["Front", "Back"])
    write_imagestack("App Icon - App Store.imagestack", 1280, 768, (1,), default_layers, ["Front", "Back"])
    write_top_shelf("Top Shelf Image", 1920, 720, "top", wordmark)
    write_top_shelf("Top Shelf Image Wide", 2320, 720, "wide", wordmark)
    classic = radial_background(1024, 1024)
    classic.alpha_composite(centered_logo(1024, 1024, ICON_LOGO_FRAC))
    primary = Path(IOS_ICON)
    face, tv_tile = mascot_layers(1024, 1024)
    tv_tile.alpha_composite(face)
    for label, icon in [("Classic", classic), ("Mascot", tv_tile)]:
        alternate = primary.parent.with_name(label + ".appiconset")
        alternate.mkdir(exist_ok=True)
        shutil.copyfile(primary.with_name("Contents.json"), alternate / "Contents.json")
        icon.convert("RGB").save(alternate / primary.name)
    write_mobile_icons(primary, tv_tile, classic)
    for label, render in [("Default", default_layers), *alternates.items(),
                          ("Mascot", mascot_layers), ("Classic", icon_layers)]:
        *foreground, back = render(400, 240)
        for layer in reversed(foreground):
            back.alpha_composite(layer)
        write_image(tv_catalog, "BrandPreview" + label, back)
    print("done")


if __name__ == "__main__":
    main()
