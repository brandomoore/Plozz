"""Render local, labeled comparisons from native screenshot JPEGs."""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


_NAMES = {"tv": "tvOS", "mac": "macOS", "ipad": "iPad", "iphone": "iPhone", "duo": "iPhone Duo"}
_WIDTH = 2560
_HEIGHT = 1024
_GAP = 20
_LABEL = 36


def _font(size):
    for name in ("/System/Library/Fonts/Supplemental/Arial.ttf", "DejaVuSans.ttf"):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            pass
    return ImageFont.load_default(size=size)


def _layout(captures, output):
    if unknown := captures.keys() - _NAMES.keys():
        raise ValueError(f"Unknown platforms: {sorted(unknown)}")
    ratios = {}
    for key in _NAMES:
        if key not in captures:
            continue
        path = captures[key]
        if output.exists() and output.samefile(path):
            raise ValueError("The comparison cannot be a source screenshot")
        with Image.open(path, formats=["JPEG"]) as image:
            ratios[key] = image.width / image.height

    # Stack the wide TV and Mac frames beside the taller mobile captures.
    columns = [[key] for key in ratios]
    if len(columns) > 2 and ratios.get("tv", 0) > 1 and ratios.get("mac", 0) > 1:
        columns[:2] = [["tv", "mac"]]
    if not columns:
        return [], 0, _LABEL

    # A stack shares one width; its height includes an extra label and gutter.
    aspects = [1 / sum(1 / ratios[key] for key in column) for column in columns]
    available = _WIDTH - _GAP * (len(columns) - 1)
    height = min(_HEIGHT, int(available / sum(aspects)))
    if height <= _LABEL + _GAP:
        raise ValueError("Screenshot proportions too wide for a comparison")
    tiles = []
    x = 0
    for column, aspect in zip(columns, aspects):
        width = max(1, round(aspect * (height - (len(column) - 1) * (_LABEL + _GAP))))
        y = 0
        for key in column:
            h = height if len(column) == 1 else round(width / ratios[key])
            tiles.append((key, x, y, width, h))
            y += _LABEL + h + _GAP
        x += max(width, 150) + _GAP
    return tiles, x - _GAP, height + _LABEL


def _lines(text, font, width):
    text = " ".join(text.split())
    if not text:
        raise ValueError("Feature and scene names must not be blank")
    while font.getlength(text) > width:
        end = max(1, int(len(text) * width / font.getlength(text)))
        while end > 1 and font.getlength(text[:end]) > width:
            end -= 1
        space = text.rfind(" ", 0, end + 1)
        if space > 0:
            end = space
        yield text[:end]
        text = text[end:].lstrip()
    yield text


def render_sheet(directory: Path, title: str, rows: list[tuple[str, dict[str, Path]]]) -> Path:
    """Write comparison.jpg, omitting absent platforms and rejecting invalid JPEGs."""
    output = directory / "comparison.jpg"
    if not any(captures for _, captures in rows):
        raise ValueError("No screenshots to compare")
    layouts = [_layout(captures, output) for _, captures in rows]
    width = max(560, max(w for _, w, _ in layouts))
    heading, scene, label = _font(40), _font(30), _font(23)
    titles = list(_lines(title, heading, width))
    scenes = [list(_lines(name, scene, width)) for name, _ in rows]
    height = _GAP + 50 * len(titles) + sum(
        _GAP * 2 + 42 * len(lines) + h for lines, (_, _, h) in zip(scenes, layouts)
    )
    if height > 32000 or (width + 2 * _GAP) * height > 40_000_000:
        raise ValueError("Comparison too large; split the scenes across sheets")

    sheet = Image.new("RGB", (width + 2 * _GAP, height), "#161719")
    draw = ImageDraw.Draw(sheet)
    y = _GAP
    for line in titles:
        draw.text((_GAP, y), line, font=heading, fill="#ffffff")
        y += 50
    for (_, captures), lines, (tiles, w, h) in zip(rows, scenes, layouts):
        y += _GAP
        draw.line((_GAP, y - 8, width + _GAP, y - 8), fill="#414246")
        for line in lines:
            draw.text((_GAP, y), line, font=scene, fill="#f3f3f4")
            y += 42
        if not tiles:
            draw.text((_GAP, y), "No captures", font=label, fill="#c6c7ca")
        for key, dx, dy, tw, th in tiles:
            x = _GAP + (width - w) // 2 + dx
            draw.text((x, y + dy), _NAMES[key], font=label, fill="#c6c7ca")
            with Image.open(captures[key], formats=["JPEG"]) as image:
                image.draft("RGB", (tw, th))
                tile = image.resize((tw, th), Image.Resampling.LANCZOS, reducing_gap=2)
                sheet.paste(tile, (x, y + dy + _LABEL))
        y += h + _GAP
    sheet.save(output, quality=92, subsampling=0)
    return output
