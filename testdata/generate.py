#!/usr/bin/env python3
"""AI メタデータ付きのテスト画像を生成する。

必要なもの: Pillow(WebP / AVIF 対応)、NumPy、exiftool、sips(macOS 標準)
使い方: python3 testdata/generate.py

C2PA は構造だけを再現した未署名のダミーで、署名検証は通らない。
"""

import json
import shutil
import struct
import subprocess
import tempfile
import uuid
import zlib
from pathlib import Path

import numpy as np
from PIL import Image
from PIL.PngImagePlugin import PngInfo

OUT = Path(__file__).resolve().parent
SIZE = (800, 600)

A1111 = (
    "a lighthouse on a cliff at sunset, 夕焼け, highly detailed\n"
    "Negative prompt: blurry, lowres, watermark\n"
    "Steps: 28, Sampler: DPM++ 2M Karras, CFG scale: 7, Seed: 1234567890, "
    "Size: 800x600, Model hash: 0123456789, Model: testModel_v1"
)
COMFY_PROMPT = {
    "3": {"class_type": "KSampler", "inputs": {"seed": 42, "steps": 20, "cfg": 8.0}},
    "6": {"class_type": "CLIPTextEncode", "inputs": {"text": "a lighthouse at sunset"}},
}
COMFY_WORKFLOW = {"last_node_id": 6, "nodes": [{"id": 3, "type": "KSampler"}], "version": 0.4}
SOURCE_TYPE = "http://cv.iptc.org/newscodes/digitalsourcetype/trainedAlgorithmicMedia"

def noise(rng, size, slope):
    """つなぎ目のないフラクタルノイズ(0〜1)。slope が大きいほど滑らか。"""
    fx, fy = np.fft.rfftfreq(size), np.fft.fftfreq(size)[:, None]
    radius = np.hypot(fx, fy)
    radius[0, 0] = 1
    spectrum = np.fft.rfft2(rng.standard_normal((size, size))) / radius**slope
    spectrum[0, 0] = 0
    field = np.fft.irfft2(spectrum, (size, size))
    return (field - field.min()) / np.ptp(field)


def sample(field, x, z):
    """端で繰り返す双線形補間。"""
    size = len(field)
    x0, z0 = np.floor(x).astype(int), np.floor(z).astype(int)
    fx, fz = x - x0, z - z0
    x0, z0, x1, z1 = x0 % size, z0 % size, (x0 + 1) % size, (z0 + 1) % size
    return ((field[z0, x0] * (1 - fx) + field[z0, x1] * fx) * (1 - fz)
            + (field[z1, x0] * (1 - fx) + field[z1, x1] * fx) * fz)


def mix(a, b, t):
    return a + (b - a) * np.clip(t, 0, 1)[..., None]


# 太陽の高さ、光の色、空の上と地平線の色
LIGHTS = [
    (0.75, (1.25, 1.18, 1.05), (0.16, 0.34, 0.66), (0.66, 0.78, 0.90)),  # 昼
    (0.28, (1.60, 1.05, 0.62), (0.24, 0.33, 0.55), (0.98, 0.72, 0.48)),  # 夕方
    (0.40, (1.35, 1.12, 0.92), (0.36, 0.48, 0.66), (0.90, 0.84, 0.78)),  # 朝
]


def picture(name):
    """山と湖の写真風の画像。ファイル名ごとに地形と光が決まる。"""
    seed = zlib.crc32(name.encode())
    rng = np.random.default_rng(seed)
    width, height = SIZE
    elevation, sun, zenith, horizon = LIGHTS[seed % len(LIGHTS)]
    sun, zenith, horizon = map(np.array, (sun, zenith, horizon))
    size = 1024

    # 地形: 尾根のある山と、手前に開けた湖
    ridges = 1 - np.abs(noise(rng, size, 2.15) * 2 - 1)
    land = 115 * ridges**2 * noise(rng, size, 2.3) + 30 * noise(rng, size, 1.75)
    land -= np.percentile(land, 30)
    slope_z, slope_x = np.gradient(land)
    side = rng.choice([-1, 1])
    toward_sun = np.array([side * 0.8, elevation, 0.45])
    toward_sun /= np.linalg.norm(toward_sun)
    shade = np.ones_like(land)
    for step in range(2, 90, 2):
        moved = np.roll(land, (-round(step * toward_sun[2]), -round(step * toward_sun[0])), (0, 1))
        shade = np.minimum(shade, np.clip(1 - (moved - land - step * toward_sun[1]) / 3, 0, 1))

    # カメラから奥へ進み、画素ごとに最初に当たる距離を求める
    eye, focal, middle = 24.0, width * 0.95, height * 0.42
    columns = (np.arange(width) - width / 2) / focal
    rows = np.arange(height)[:, None]
    # 水辺が手前に来る場所に立つ
    spots = rng.integers(0, size, (300, 2))
    ahead = np.arange(5, 130, 6)
    wet = [(land[(z + ahead) % size, x] < 0).mean() - 2 * max(land[z, x] - 8, 0) for x, z in spots]
    origin_x, origin_z = spots[int(np.argmax(wet))]
    depth = np.full((height, width), np.inf)
    top = np.full(width, float(height))
    distance = 4.0
    while distance < 900:
        ground = np.maximum(sample(land, origin_x + columns * distance,
                                   np.full(width, origin_z + distance)), 0)
        line = middle + (eye - ground) / distance * focal
        depth[(rows >= line) & (rows < top)] = distance
        top = np.minimum(top, line)
        distance *= 1.003

    # 空と雲
    up = np.clip((middle - rows) / middle, 0, 1) * np.ones(width)
    image = mix(horizon, zenith, up**0.7)
    sky_distance = 60 / (up + 0.12)
    clouds = sample(noise(rng, size, 1.7), columns * sky_distance * 2.2 + 300, sky_distance * 1.6)
    cover = np.clip((clouds - 0.50) * 5, 0, 1) * np.clip(up * 5, 0, 1)
    image = mix(image, 0.55 * horizon + 0.42 * sun, cover * 0.8)
    glow = np.exp(-((columns - side * 0.5) ** 2 * 5 + up**2 * 6))
    image = image + (0.22 * glow)[..., None] * sun

    # 地面: 草、森、岩、雪
    hit = np.isfinite(depth)
    far = np.where(hit, depth, 1)
    x, z = origin_x + columns * far, origin_z + far
    level = sample(land, x, z)
    dx, dz = sample(slope_x, x, z), sample(slope_z, x, z)
    detail = noise(rng, size, 0.9)
    grain = sample(detail, x * 9, z * 9) - 0.5
    fine = sample(detail, x * 37, z * 37) - 0.5
    steep = np.hypot(dx, dz)
    peak = np.percentile(land, 97)
    grass, forest = np.array([0.23, 0.25, 0.10]), np.array([0.07, 0.115, 0.055])
    rock, snow = np.array([0.31, 0.28, 0.25]), np.array([0.88, 0.90, 0.95])
    ground = mix(np.broadcast_to(grass, (*hit.shape, 3)), forest, (level - 4) / 10 + grain * 5)
    ground = mix(ground, rock, (steep - 0.75) * 2.5 + (level / peak - 0.45) * 3 + grain * 3)
    ground = mix(ground, snow, (level / peak - 0.80) * 6 - (steep - 0.9) * 1.5 + grain * 4)
    ground = mix(ground, rock * 0.8, 1 - level / 1.2)
    normal = np.stack([-(dx + grain * 1.2), np.ones_like(dx), -(dz + fine * 1.2)], -1)
    normal /= np.linalg.norm(normal, axis=-1, keepdims=True)
    direct = np.clip(normal @ toward_sun, 0, 1) * sample(shade, x, z)
    ground = ground * (1 + 0.9 * (grain + fine))[..., None]
    ground = ground * (1.5 * direct[..., None] * sun + 0.42 * (zenith + 0.35))
    haze = 1 - np.exp(-far / 650)
    ground = mix(ground, horizon * 0.92, haze)
    water = hit & (level <= 0)
    image = np.where((hit & ~water)[..., None], ground, image)

    # 水面: 上下を反転した景色を、さざ波で揺らす
    waves = sample(detail, x * 3, z * 14) - 0.5
    mirrored = 2 * middle - rows + waves * 170 * np.clip((rows - middle) / height, 0, 1)
    mirrored = np.clip(np.abs(mirrored), 0, middle - 1).astype(int)
    shift = np.clip(np.arange(width) + waves * 10, 0, width - 1).astype(int)
    angle = np.clip((rows - middle) / (height - middle), 0, 1) * np.ones(width)
    lake = mix(image[mirrored, shift] * 0.86, np.array([0.035, 0.085, 0.10]), 0.12 + 0.6 * angle)
    lake = mix(lake, horizon * 0.92, haze * 0.6)
    image = np.where(water[..., None], lake, image)

    # カメラらしさ: 階調、周辺減光、粒状ノイズ
    image = np.clip(image, 0, None)
    image = image * (1.0 + 0.15 * image) / (0.92 + 0.32 * image)
    image *= (1 - 0.35 * (columns**2 + ((rows - height / 2) / focal) ** 2))[..., None]
    image = np.clip(image, 0, 1) ** (1 / 1.2)
    image = mix(image, image * image * (3 - 2 * image), np.full(hit.shape, 0.6))
    image = np.clip(image + (image - image.mean(-1, keepdims=True)) * 0.18, 0, 1)
    image += rng.normal(0, 0.008, (height, width, 1)) + rng.normal(0, 0.004, image.shape)
    return Image.fromarray((np.clip(image, 0, 1) * 255).round().astype(np.uint8))


def exif(main=None, comment=None):
    """comment は A1111 と同じく UTF-16BE の UserComment に入れる。"""
    data = Image.Exif()
    for tag, value in (main or {}).items():
        data[tag] = value
    if comment:
        data.get_ifd(0x8769)[0x9286] = b"UNICODE\0" + comment.encode("utf-16-be")
    return data


def xmp(attributes, elements=""):
    return (
        '<?xpacket begin="\ufeff" id="W5M0MpCehiHzreSzNTczkc9d"?>'
        '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
        '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
        '<rdf:Description rdf:about=""'
        ' xmlns:xmp="http://ns.adobe.com/xap/1.0/"'
        ' xmlns:dc="http://purl.org/dc/elements/1.1/"'
        ' xmlns:Iptc4xmpExt="http://iptc.org/std/Iptc4xmpExt/2008-02-29/"'
        f" {attributes}>{elements}</rdf:Description></rdf:RDF></x:xmpmeta>"
        '<?xpacket end="w"?>'
    ).encode()


def exiftool(path, *arguments):
    subprocess.run(
        ["exiftool", "-q", "-overwrite_original", "-charset", "iptc=UTF8", *arguments, str(path)],
        check=True)


# MARK: C2PA


def cbor(value):
    def head(major, n):
        if n < 24:
            return bytes([major << 5 | n])
        if n < 256:
            return bytes([major << 5 | 24, n])
        return bytes([major << 5 | 25]) + struct.pack(">H", n)

    if isinstance(value, str):
        return head(3, len(value.encode())) + value.encode()
    if isinstance(value, list):
        return head(4, len(value)) + b"".join(map(cbor, value))
    return head(5, len(value)) + b"".join(cbor(k) + cbor(v) for k, v in value.items())


def box(kind, data):
    return struct.pack(">I", len(data) + 8) + kind + data


def jumbf(kind, label, *contents):
    description = kind + bytes.fromhex("00110010800000AA00389B71") + b"\x03" + label.encode() + b"\0"
    return box(b"jumb", box(b"jumd", description) + b"".join(contents))


def c2pa():
    actions = {"actions": [{
        "action": "c2pa.created",
        "digitalSourceType": SOURCE_TYPE,
        "softwareAgent": "Test Image Generator",
    }]}
    claim = {"claim_generator": "ai-meta-cleaner-testdata/1.0", "dc:title": "test image"}
    manifest = "urn:uuid:" + str(uuid.uuid5(uuid.NAMESPACE_URL, "ai-meta-cleaner"))
    return jumbf(
        b"c2pa", "c2pa",
        jumbf(
            b"c2ma", manifest,
            jumbf(b"c2as", "c2pa.assertions",
                  jumbf(b"cbor", "c2pa.actions", box(b"cbor", cbor(actions)))),
            jumbf(b"c2cl", "c2pa.claim", box(b"cbor", cbor(claim)))))


def add_c2pa(path):
    data = path.read_bytes()
    store = c2pa()
    if path.suffix == ".jpg":
        # APP0 (JFIF) の直後に APP11 を入れる。
        end = 4 + struct.unpack(">H", data[4:6])[0]
        payload = b"JP" + struct.pack(">HI", 1, 1) + store
        data = data[:end] + b"\xff\xeb" + struct.pack(">H", len(payload) + 2) + payload + data[end:]
    elif path.suffix == ".png":
        body = b"caBX" + store
        chunk = struct.pack(">I", len(store)) + body + struct.pack(">I", zlib.crc32(body))
        data = data[:33] + chunk + data[33:]
    elif path.suffix == ".webp":
        data += b"C2PA" + struct.pack("<I", len(store)) + store + b"\0" * (len(store) % 2)
        data = data[:4] + struct.pack("<I", len(data) - 8) + data[8:]
    else:
        # 画像データの位置がずれないように末尾へ置く。
        identifier = bytes.fromhex("D8FEC3D61B0E483C92975828877EC481")
        data += box(b"uuid", identifier + bytes(4) + b"manifest\0" + bytes(8) + store)
    path.write_bytes(data)


# MARK: 画像


def save(name, **options):
    path = OUT / name
    if path.suffix in (".heic", ".heif"):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "source.png"
            picture(name).save(source)
            subprocess.run(["sips", "-s", "format", "heic", str(source), "--out", str(path)],
                           check=True, capture_output=True)
    else:
        picture(name).save(path, **options)
    return path


def text(**entries):
    info = PngInfo()
    for key, value in entries.items():
        key = key.replace("_time", " time")
        try:
            value.encode("latin-1")
            info.add_text(key, value)
        except UnicodeEncodeError:
            info.add_itxt(key, value)
    return info


def main():
    ai_xmp = xmp(f'Iptc4xmpExt:DigitalSourceType="{SOURCE_TYPE}" xmp:CreatorTool="Adobe Firefly"')
    a1111 = exif(comment=A1111)

    # JPEG
    save("jpeg_a1111_exif.jpg", quality=90, exif=a1111)
    save("jpeg_software_exif.jpeg", quality=90,
         exif=exif({0x0131: "ComfyUI", 0x013B: "Test Artist"}))
    save("jpeg_firefly_xmp.jpg", quality=90, xmp=ai_xmp)
    exiftool(save("jpeg_google_iptc.jpg", quality=90),
             "-IPTC:Credit=Made with Google AI", "-IPTC:City=Tokyo")
    save("jpeg_comment.jpg", quality=90, comment=A1111.encode())
    add_c2pa(save("jpeg_c2pa.jpg", quality=90))
    path = save("jpeg_all.jpg", quality=90, exif=a1111, xmp=ai_xmp)
    exiftool(path, "-IPTC:Credit=Made with Google AI")
    add_c2pa(path)

    # PNG
    save("png_a1111_text.png", pnginfo=text(parameters=A1111))
    save("png_comfyui_text.png", pnginfo=text(
        prompt=json.dumps(COMFY_PROMPT), workflow=json.dumps(COMFY_WORKFLOW)))
    save("png_novelai_text.png", pnginfo=text(
        Title="AI generated image", Description="lighthouse, sunset", Software="NovelAI",
        Source="NovelAI Diffusion", Generation_time="1.23",
        Comment=json.dumps({"steps": 28, "sampler": "k_euler", "seed": 42})))
    compressed = PngInfo()
    compressed.add_text("parameters", A1111.replace("夕焼け, ", ""), zip=True)
    save("png_a1111_ztxt.png", pnginfo=compressed)
    info = PngInfo()
    info.add_itxt("XML:com.adobe.xmp", ai_xmp.decode())
    save("png_firefly_xmp.png", pnginfo=info)
    add_c2pa(save("png_c2pa.png"))

    # WebP
    save("webp_a1111_exif.webp", quality=90, exif=a1111)
    save("webp_firefly_xmp.webp", quality=90, xmp=ai_xmp)
    # C2PA には拡張形式 (VP8X) が必要なので、AI と関係のない Exif も入れる。
    add_c2pa(save("webp_c2pa.webp", quality=90, exif=exif({0x013B: "Test Artist"})))

    # HEIC / HEIF / AVIF
    exiftool(save("heic_a1111_exif.heic"), f"-EXIF:UserComment={A1111}")
    exiftool(save("heic_firefly_xmp.heic"), f"-XMP-iptcExt:DigitalSourceType={SOURCE_TYPE}",
             "-XMP-xmp:CreatorTool=Adobe Firefly")
    add_c2pa(save("heic_c2pa.heic"))
    exiftool(save("heif_software_exif.heif"), "-EXIF:Software=ComfyUI")
    # Pillow は UserComment だけの Exif を AVIF に書き込まない。
    exiftool(save("avif_a1111_exif.avif", quality=80), f"-EXIF:UserComment={A1111}")
    save("avif_firefly_xmp.avif", quality=80, xmp=ai_xmp)
    add_c2pa(save("avif_c2pa.avif", quality=80))

    # アプリが対応していない形式
    save("unsupported_software.tiff", compression="tiff_lzw", tiffinfo={0x0131: "ComfyUI"})

    # AI で生成していない写真。説明文に OpenAI とあっても検出してはいけない。
    save("control_camera.jpg", quality=90, exif=exif({
        0x010F: "Test Camera Co.", 0x0110: "TC-1", 0x0131: "TC-1 Firmware 1.0",
        0x010E: "Photo of the OpenAI office"}))


if __name__ == "__main__":
    for tool in ("exiftool", "sips"):
        if not shutil.which(tool):
            raise SystemExit(f"{tool} が見つかりません")
    main()
