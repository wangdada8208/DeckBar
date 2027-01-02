#!/usr/bin/env python3
import argparse
import hashlib
import io
from pathlib import Path
import random
import shutil
import struct
import subprocess
import zlib

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets"
APP_ICON_PATH = ASSETS / "AppIcon.png"
APP_ICONSET_DIR = ASSETS / "AppIcon.iconset"
APP_ICONSET_SHA_PATH = ASSETS / "AppIcon.iconset.sha256"
DMG_BACKGROUND_PATH = ASSETS / "dmg-background.png"

ICONSET_SIZES = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

try:
    from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps
    HAS_PIL = True
except ImportError:
    HAS_PIL = False

try:
    import imagequant
    HAS_IMAGEQUANT = True
except ImportError:
    HAS_IMAGEQUANT = False

try:
    import oxipng
    HAS_OXIPNG = True
except ImportError:
    HAS_OXIPNG = False


def write_plain_png(path: Path, width: int, height: int, color: tuple[int, int, int, int]) -> None:
    row = bytes(color) * width
    raw = b"".join(b"\x00" + row for _ in range(height))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack("!I", len(data)) + kind + data + struct.pack("!I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    payload = b"\x89PNG\r\n\x1a\n"
    payload += chunk(b"IHDR", struct.pack("!IIBBBBB", width, height, 8, 6, 0, 0, 0))
    payload += chunk(b"IDAT", zlib.compress(raw, 9))
    payload += chunk(b"IEND", b"")
    path.write_bytes(payload)


if HAS_PIL:
    RESAMPLE = Image.Resampling.LANCZOS

    def vertical_gradient(size: tuple[int, int], top: tuple[int, int, int], bottom: tuple[int, int, int]) -> Image.Image:
        width, height = size
        gradient = Image.new("RGB", (1, height))
        pixels = []
        for y in range(height):
            t = y / max(1, height - 1)
            pixels.append(tuple(int(top[i] * (1 - t) + bottom[i] * t) for i in range(3)))
        gradient.putdata(pixels)
        return gradient.resize((width, height), RESAMPLE)

    def radial_glow(size: tuple[int, int], center: tuple[float, float], radius: float, color: tuple[int, int, int], alpha: int) -> Image.Image:
        width, height = size
        glow = Image.new("RGBA", (width, height), (0, 0, 0, 0))
        draw = ImageDraw.Draw(glow)
        steps = 34
        for index in range(steps, 0, -1):
            scale = index / steps
            layer_alpha = int(alpha * (1 - scale) ** 1.7 / 7)
            rx = radius * scale
            ry = radius * scale * 0.72
            box = [center[0] - rx, center[1] - ry, center[0] + rx, center[1] + ry]
            draw.ellipse(box, fill=(color[0], color[1], color[2], max(1, layer_alpha)))
        return glow.filter(ImageFilter.GaussianBlur(radius / 9))

    def add_noise(image: Image.Image, amount: int = 7, seed: int = 42) -> None:
        rng = random.Random(seed)
        noise_size = (160, 160)
        noise = Image.new("L", noise_size)
        noise.putdata([rng.randrange(256) for _ in range(noise_size[0] * noise_size[1])])
        noise = noise.resize(image.size, Image.Resampling.BILINEAR)
        overlay = ImageOps.colorize(noise, black=(0, 0, 0), white=(255, 255, 255)).convert("RGBA")
        overlay.putalpha(noise.point(lambda value: int(amount * value / 255)))
        image.alpha_composite(overlay)

    def load_font(candidates: list[str], size: int, index: int = 0) -> ImageFont.FreeTypeFont:
        for candidate in candidates:
            path = Path(candidate)
            if path.exists():
                try:
                    return ImageFont.truetype(str(path), size=size, index=index)
                except OSError:
                    continue
        return ImageFont.load_default()

    def inter_font(weight: str, size: int) -> ImageFont.FreeTypeFont:
        return load_font([
            f"/usr/share/fonts/opentype/inter/InterDisplay-{weight}.otf",
            f"/usr/share/fonts/opentype/inter/Inter-{weight}.otf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        ], size)

    def cjk_font(weight: str, size: int) -> ImageFont.FreeTypeFont:
        filename = "NotoSansCJK-Bold.ttc" if weight == "Bold" else "NotoSansCJK-Regular.ttc"
        return load_font([
            f"/usr/share/fonts/opentype/noto/{filename}",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        ], size)

    def load_authoritative_app_icon() -> Image.Image:
        if not APP_ICON_PATH.is_file():
            raise SystemExit(f"error: authoritative app icon not found at {APP_ICON_PATH}")
        with Image.open(APP_ICON_PATH) as source:
            if source.size != (1024, 1024):
                raise SystemExit(f"error: {APP_ICON_PATH} size is {source.size}, expected (1024, 1024)")
            if "A" not in source.getbands():
                raise SystemExit(f"error: {APP_ICON_PATH} must include an alpha channel (RGBA)")
            return source.convert("RGBA")

    def draw_centered_text(draw: ImageDraw.ImageDraw, xy: tuple[float, float], text: str, font: ImageFont.FreeTypeFont, fill: tuple[int, int, int, int], shadow: bool = False) -> None:
        x, y = xy
        if shadow:
            draw.text((x, y + 2), text, font=font, fill=(6, 10, 17, 255), anchor="mm")
        draw.text((x, y), text, font=font, fill=fill, anchor="mm")

    def generate_dmg_background(icon: Image.Image) -> Image.Image:
        width, height = 1320, 840
        image = vertical_gradient((width, height), top=(34, 47, 67), bottom=(13, 18, 29)).convert("RGBA")

        image.alpha_composite(radial_glow((width, height), (width * 0.18, height * 0.02), 510, (68, 130, 210), 95))
        image.alpha_composite(radial_glow((width, height), (width * 0.84, height * 0.68), 560, (36, 155, 185), 58))
        add_noise(image, amount=6, seed=19)

        pattern_layer = Image.new("RGBA", (width, height), (0, 0, 0, 0))
        pattern_draw = ImageDraw.Draw(pattern_layer)
        for x in range(-height, width, 180):
            pattern_draw.line((x, 0, x + height, height), fill=(255, 255, 255, 7), width=1)
        image.alpha_composite(pattern_layer)

        draw = ImageDraw.Draw(image)

        title_font = inter_font("Bold", 56)
        subtitle_font = cjk_font("Regular", 27)
        arrow_font = cjk_font("Bold", 22)
        body_font = cjk_font("Regular", 23)
        body_bold = cjk_font("Bold", 23)

        brand_size = 72
        brand_gap = 14
        brand_icon = icon.resize((brand_size, brand_size), RESAMPLE)
        brand_text = "DeckBar"
        text_bbox = draw.textbbox((0, 0), brand_text, font=title_font)
        text_width = text_bbox[2] - text_bbox[0]
        total_width = brand_size + brand_gap + text_width
        start_x = (width - total_width) / 2
        image.alpha_composite(brand_icon, (int(start_x), 54))
        draw.text((start_x + brand_size + brand_gap, 90), brand_text, font=title_font, fill=(245, 249, 255, 255), anchor="lm")
        draw_centered_text(draw, (width / 2, 153), "Mac 状态栏全能控制中心", subtitle_font, (178, 194, 215, 255))

        left_center = (340, 470)
        right_center = (980, 470)
        for center, color in [(left_center, (80, 157, 255)), (right_center, (80, 220, 210))]:
            halo = radial_glow((width, height), center, 150, color, 95)
            image.alpha_composite(halo)
        draw = ImageDraw.Draw(image)

        decoration_layer = Image.new("RGBA", (width, height), (0, 0, 0, 0))
        decoration_draw = ImageDraw.Draw(decoration_layer)
        for center in [left_center, right_center]:
            x, y = center
            decoration_draw.rounded_rectangle((x - 108, y - 108, x + 108, y + 108), radius=42, outline=(255, 255, 255, 32), width=2)

        arrow_y = 470
        decoration_draw.line((505, arrow_y, 800, arrow_y), fill=(159, 210, 255, 190), width=9)
        decoration_draw.polygon([(800, arrow_y - 22), (848, arrow_y), (800, arrow_y + 22)], fill=(159, 210, 255, 210))
        divider_width = 490
        decoration_draw.rounded_rectangle(
            ((width - divider_width) / 2, 655, (width + divider_width) / 2, 656),
            radius=1,
            fill=(255, 255, 255, 42),
        )
        image.alpha_composite(decoration_layer)

        draw_centered_text(draw, (660, arrow_y + 58), "拖入 Applications 安装", arrow_font, (199, 220, 241, 255), shadow=True)
        draw_centered_text(draw, (width / 2, 707), "把左侧 DeckBar 拖到右侧 Applications 文件夹，即可完成安装。", body_bold, (231, 239, 248, 255), shadow=True)
        draw_centered_text(draw, (width / 2, 758), "首次打开如被系统拦截：右键 DeckBar 并选择“打开”，或在“系统设置 → 隐私与安全性”中允许。", body_font, (166, 181, 202, 255), shadow=True)

        border_layer = Image.new("RGBA", (width, height), (0, 0, 0, 0))
        border_draw = ImageDraw.Draw(border_layer)
        border_draw.rounded_rectangle((18, 18, width - 18, height - 18), radius=30, outline=(255, 255, 255, 24), width=2)
        image.alpha_composite(border_layer)
        return image


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def optimize_png_bytes(data: bytes) -> bytes:
    if HAS_OXIPNG:
        optimized = oxipng.optimize_from_memory(data, level=4, strip=oxipng.StripChunks.safe())
        if len(optimized) < len(data):
            data = optimized
    elif HAS_PIL:
        with Image.open(io.BytesIO(data)) as img:
            buf = io.BytesIO()
            img.save(buf, format="PNG", optimize=True, compress_level=9)
            pil_data = buf.getvalue()
            if len(pil_data) < len(data):
                data = pil_data
    return data


def clean_transparent_rgb(rgba: "Image.Image", size: int) -> "Image.Image":
    pixels = list(rgba.get_flattened_data() if hasattr(rgba, "get_flattened_data") else rgba.getdata())
    cleaned = Image.new("RGBA", (size, size))
    cleaned.putdata([(0, 0, 0, 0) if a == 0 else (r, g, b, a) for r, g, b, a in pixels])
    return cleaned


def render_iconset_slice_bytes(size: int, magick_bin: str | None) -> tuple[bytes, str]:
    if HAS_PIL and HAS_IMAGEQUANT:
        with Image.open(APP_ICON_PATH) as source:
            rgba = source.convert("RGBA")
            if size != 1024:
                rgba = rgba.resize((size, size), RESAMPLE)
            cleaned = clean_transparent_rgb(rgba, size)
            target = (
                imagequant.quantize_pil_image(cleaned, dithering_level=0.5, max_colors=192)
                if size >= 128
                else cleaned
            )
            buf = io.BytesIO()
            target.save(buf, format="PNG", compress_level=9)
            data = optimize_png_bytes(buf.getvalue())
            encoder = "imagequant+oxipng" if HAS_OXIPNG else "imagequant"
            return data, encoder

    if magick_bin is not None:
        cmd = [magick_bin, str(APP_ICON_PATH)]
        if size != 1024:
            cmd += ["-filter", "Lanczos", "-resize", f"{size}x{size}"]
        cmd += ["-alpha", "background", "-background", "rgba(0,0,0,0)"]
        if size >= 128:
            cmd += ["-quantize", "Lab", "-dither", "Riemersma", "-colors", "256"]
        cmd += ["-strip", "-define", "png:compression-level=9", "PNG:-"]
        data = optimize_png_bytes(subprocess.check_output(cmd))
        return data, "magick"

    if not HAS_PIL:
        raise SystemExit("error: either ImageMagick ('magick') or Pillow is required to generate AppIcon.iconset")

    with Image.open(APP_ICON_PATH) as source:
        rgba = source.convert("RGBA")
        if size != 1024:
            rgba = rgba.resize((size, size), RESAMPLE)
        cleaned = clean_transparent_rgb(rgba, size)
        target = cleaned.quantize(colors=256, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE) if size >= 128 else cleaned
        buf = io.BytesIO()
        target.save(buf, format="PNG", optimize=True, compress_level=9)
        return buf.getvalue(), "pillow"


def generate_app_iconset() -> None:
    if not APP_ICON_PATH.is_file():
        raise SystemExit(f"error: authoritative app icon not found at {APP_ICON_PATH}")
    magick_bin = shutil.which("magick")
    if APP_ICONSET_DIR.exists():
        shutil.rmtree(APP_ICONSET_DIR)
    APP_ICONSET_DIR.mkdir(parents=True, exist_ok=True)
    total_bytes = 0
    tool = "unknown"
    for filename, size in ICONSET_SIZES:
        payload, tool = render_iconset_slice_bytes(size, magick_bin)
        (APP_ICONSET_DIR / filename).write_bytes(payload)
        total_bytes += len(payload)
    digest = sha256_file(APP_ICON_PATH)
    APP_ICONSET_SHA_PATH.write_text(f"{digest}  {APP_ICON_PATH.name}\n", encoding="utf-8")
    print(f"generated {APP_ICONSET_DIR.relative_to(ROOT)} ({len(ICONSET_SIZES)} slices, {total_bytes} bytes, tool={tool})")
    print(f"wrote {APP_ICONSET_SHA_PATH.relative_to(ROOT)} (sha256={digest})")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--iconset-only", action="store_true", help="only regenerate assets/AppIcon.iconset and its checksum")
    args = parser.parse_args()

    ASSETS.mkdir(parents=True, exist_ok=True)
    if args.iconset_only:
        generate_app_iconset()
        return

    if not HAS_PIL:
        if not APP_ICON_PATH.is_file():
            write_plain_png(APP_ICON_PATH, 1024, 1024, (11, 29, 58, 255))
        write_plain_png(DMG_BACKGROUND_PATH, 1320, 840, (25, 34, 48, 255))
        print("warning: Pillow 不可用，已保留现有 AppIcon.png 并生成纯 Python 兜底 DMG 背景。")
    else:
        icon = load_authoritative_app_icon()
        background = generate_dmg_background(icon)
        background.save(DMG_BACKGROUND_PATH, optimize=True)

        with Image.open(DMG_BACKGROUND_PATH) as generated:
            if generated.size != (1320, 840):
                raise SystemExit(f"error: {DMG_BACKGROUND_PATH} size is {generated.size}, expected (1320, 840)")
        if DMG_BACKGROUND_PATH.stat().st_size < 10_000:
            raise SystemExit(f"error: {DMG_BACKGROUND_PATH} looks too small to be a valid rendered asset")
        print(f"verified {APP_ICON_PATH.relative_to(ROOT)} 1024x1024 ({APP_ICON_PATH.stat().st_size} bytes)")
        print(f"generated {DMG_BACKGROUND_PATH.relative_to(ROOT)} 1320x840 ({DMG_BACKGROUND_PATH.stat().st_size} bytes)")

    generate_app_iconset()


if __name__ == "__main__":
    main()
