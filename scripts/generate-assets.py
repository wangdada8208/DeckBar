#!/usr/bin/env python3
from pathlib import Path
import math
import random
import struct
import zlib

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets"
APP_ICON_PATH = ASSETS / "AppIcon.png"
DMG_BACKGROUND_PATH = ASSETS / "dmg-background.png"

try:
    from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps
    HAS_PIL = True
except ImportError:
    HAS_PIL = False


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

    def rounded_mask(size: tuple[int, int], box: tuple[int, int, int, int], radius: int) -> Image.Image:
        mask = Image.new("L", size, 0)
        draw = ImageDraw.Draw(mask)
        draw.rounded_rectangle(box, radius=radius, fill=255)
        return mask

    def draw_sun(draw: ImageDraw.ImageDraw, center: tuple[float, float], radius: float, color: tuple[int, int, int, int]) -> None:
        cx, cy = center
        ray_inner = radius * 0.68
        ray_outer = radius * 1.02
        for index in range(12):
            angle = math.tau * index / 12
            x1 = cx + math.cos(angle) * ray_inner
            y1 = cy + math.sin(angle) * ray_inner
            x2 = cx + math.cos(angle) * ray_outer
            y2 = cy + math.sin(angle) * ray_outer
            draw.line((x1, y1, x2, y2), fill=color, width=max(4, int(radius * 0.15)))
        draw.ellipse((cx - radius * 0.52, cy - radius * 0.52, cx + radius * 0.52, cy + radius * 0.52), fill=color)

    def draw_bolt(draw: ImageDraw.ImageDraw, center: tuple[float, float], size: float, color: tuple[int, int, int, int]) -> None:
        cx, cy = center
        points = [
            (cx + size * 0.14, cy - size * 0.72),
            (cx - size * 0.45, cy + size * 0.10),
            (cx - size * 0.05, cy + size * 0.10),
            (cx - size * 0.18, cy + size * 0.72),
            (cx + size * 0.47, cy - size * 0.10),
            (cx + size * 0.08, cy - size * 0.10),
        ]
        draw.polygon(points, fill=color)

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

    def generate_app_icon() -> Image.Image:
        scale = 2
        output = 1024
        size = output * scale
        canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))

        margin = 72 * scale
        body_box = (margin, margin, size - margin, size - margin)
        radius = 214 * scale
        mask = rounded_mask((size, size), body_box, radius)

        silhouette = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        silhouette.putalpha(mask)
        shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        shadow.alpha_composite(silhouette, (0, 10 * scale))
        shadow = shadow.filter(ImageFilter.GaussianBlur(22 * scale))
        shadow.putalpha(shadow.getchannel("A").point(lambda value: int(value * 0.32)))
        canvas.alpha_composite(shadow)

        base = vertical_gradient(size=(size, size), top=(16, 39, 79), bottom=(4, 9, 22)).convert("RGBA")
        diagonal = Image.linear_gradient("L").resize((size, size)).rotate(23, resample=Image.Resampling.BICUBIC)
        tint = ImageOps.colorize(diagonal, black=(3, 8, 20), mid=(13, 42, 83), white=(28, 92, 148)).convert("RGBA")
        base = Image.blend(base, tint, 0.64)
        base.putalpha(mask)
        canvas.alpha_composite(base)

        canvas.alpha_composite(radial_glow((size, size), (size * 0.27, size * 0.18), size * 0.46, (59, 139, 230), 92))
        canvas.alpha_composite(radial_glow((size, size), (size * 0.77, size * 0.83), size * 0.52, (24, 203, 222), 54))

        clipped_highlight = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        highlight_draw = ImageDraw.Draw(clipped_highlight)
        highlight_draw.ellipse((size * 0.08, -size * 0.24, size * 0.94, size * 0.48), fill=(255, 255, 255, 34))
        clipped_highlight.putalpha(Image.composite(clipped_highlight.getchannel("A"), Image.new("L", (size, size), 0), mask))
        clipped_highlight = clipped_highlight.filter(ImageFilter.GaussianBlur(8 * scale))
        canvas.alpha_composite(clipped_highlight)

        border = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        border_draw = ImageDraw.Draw(border)
        border_draw.rounded_rectangle(body_box, radius=radius, outline=(255, 255, 255, 72), width=3 * scale)
        inset = 7 * scale
        border_draw.rounded_rectangle(
            (body_box[0] + inset, body_box[1] + inset, body_box[2] - inset, body_box[3] - inset),
            radius=radius - inset,
            outline=(0, 0, 0, 86),
            width=2 * scale,
        )
        canvas.alpha_composite(border)

        pill_box = (size * 0.205, size * 0.405, size * 0.795, size * 0.595)
        pill_radius = int((pill_box[3] - pill_box[1]) / 2)
        pill_center_y = (pill_box[1] + pill_box[3]) / 2

        glow_layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        glow_draw = ImageDraw.Draw(glow_layer)
        glow_draw.rounded_rectangle(pill_box, radius=pill_radius, fill=(48, 180, 255, 96))
        glow_layer = glow_layer.filter(ImageFilter.GaussianBlur(30 * scale))
        canvas.alpha_composite(glow_layer)

        pill_shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        pill_shadow_draw = ImageDraw.Draw(pill_shadow)
        pill_shadow_draw.rounded_rectangle((pill_box[0], pill_box[1] + 8 * scale, pill_box[2], pill_box[3] + 8 * scale), radius=pill_radius, fill=(0, 0, 0, 130))
        pill_shadow = pill_shadow.filter(ImageFilter.GaussianBlur(15 * scale))
        canvas.alpha_composite(pill_shadow)

        pill_mask = rounded_mask((size, size), pill_box, pill_radius)
        pill = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        pill_draw = ImageDraw.Draw(pill)
        pill_draw.rounded_rectangle(pill_box, radius=pill_radius, fill=(238, 248, 255, 255))

        pill_highlight = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        pill_highlight_draw = ImageDraw.Draw(pill_highlight)
        pill_highlight_draw.rounded_rectangle((pill_box[0] + 4 * scale, pill_box[1] + 4 * scale, pill_box[2] - 4 * scale, pill_box[1] + (pill_box[3] - pill_box[1]) * 0.53), radius=pill_radius, fill=(247, 252, 255, 255))
        pill_highlight.putalpha(Image.composite(pill_highlight.getchannel("A"), Image.new("L", (size, size), 0), pill_mask))
        pill.alpha_composite(pill_highlight)

        pill_draw.rounded_rectangle(pill_box, radius=pill_radius, outline=(244, 250, 253, 255), width=2 * scale)
        pill_draw.line((size * 0.5, pill_box[1] + 26 * scale, size * 0.5, pill_box[3] - 26 * scale), fill=(140, 154, 171, 255), width=3 * scale)

        sun_color = (245, 153, 32, 255)
        bolt_color = (18, 133, 235, 255)
        draw_sun(pill_draw, (size * 0.345, pill_center_y), 52 * scale, sun_color)
        draw_bolt(pill_draw, (size * 0.655, pill_center_y), 85 * scale, bolt_color)
        canvas.alpha_composite(pill)

        sparkle = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        sparkle_draw = ImageDraw.Draw(sparkle)
        for center, ray in [((size * 0.73, size * 0.30), 13 * scale), ((size * 0.29, size * 0.70), 9 * scale)]:
            cx, cy = center
            sparkle_draw.line((cx - ray, cy, cx + ray, cy), fill=(119, 219, 255, 125), width=2 * scale)
            sparkle_draw.line((cx, cy - ray, cx, cy + ray), fill=(119, 219, 255, 125), width=2 * scale)
        canvas.alpha_composite(sparkle.filter(ImageFilter.GaussianBlur(1.2 * scale)))

        texture_base = canvas.copy()
        add_noise(texture_base, amount=5, seed=7)
        texture_base.putalpha(Image.composite(canvas.getchannel("A"), Image.new("L", (size, size), 0), mask))
        canvas = texture_base

        return canvas.resize((output, output), RESAMPLE)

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

        brand_icon = icon.resize((64, 64), RESAMPLE)
        brand_text = "DeckBar"
        text_bbox = draw.textbbox((0, 0), brand_text, font=title_font)
        text_width = text_bbox[2] - text_bbox[0]
        total_width = 64 + 15 + text_width
        start_x = (width - total_width) / 2
        image.alpha_composite(brand_icon, (int(start_x), 58))
        draw.text((start_x + 79, 91), brand_text, font=title_font, fill=(245, 249, 255, 255), anchor="lm")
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


def main() -> None:
    ASSETS.mkdir(parents=True, exist_ok=True)
    if not HAS_PIL:
        write_plain_png(APP_ICON_PATH, 1024, 1024, (11, 29, 58, 255))
        write_plain_png(DMG_BACKGROUND_PATH, 1320, 840, (25, 34, 48, 255))
        print("warning: Pillow 不可用，已生成纯 Python 兜底 PNG；安装 Pillow 后可生成正式高质感资源。")
        return

    icon = generate_app_icon()
    icon.save(APP_ICON_PATH, optimize=True)
    background = generate_dmg_background(icon)
    background.save(DMG_BACKGROUND_PATH, optimize=True)

    for path, expected in [(APP_ICON_PATH, (1024, 1024)), (DMG_BACKGROUND_PATH, (1320, 840))]:
        with Image.open(path) as generated:
            if generated.size != expected:
                raise SystemExit(f"error: {path} size is {generated.size}, expected {expected}")
        if path.stat().st_size < 10_000:
            raise SystemExit(f"error: {path} looks too small to be a valid rendered asset")
        print(f"generated {path.relative_to(ROOT)} {expected[0]}x{expected[1]} ({path.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
