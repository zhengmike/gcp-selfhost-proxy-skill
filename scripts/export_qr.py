#!/usr/bin/env python3
"""Generate labeled high-contrast QR code PNGs from a list of proxy share URIs.

Compatible with Shadowrocket (iOS), v2rayNG / Hiddify (Android/Pixel), and v2rayN.

Usage:
    python3 scripts/export_qr.py --input /tmp/nodes.txt --out-dir /tmp/node_qrs
"""

import argparse
import pathlib
import re
import sys
from urllib.parse import unquote, urlsplit


def load_font(pil_font_mod, size: int):
    for fp in (
        "/System/Library/Fonts/Helvetica.ttc",
        "/System/Library/Fonts/SFNS.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
    ):
        if pathlib.Path(fp).exists():
            try:
                return pil_font_mod.truetype(fp, size)
            except Exception:
                pass
    return pil_font_mod.load_default()


def sanitize_filename(name: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "_", name).strip("_")
    return cleaned.lower() or "node"


def parse_label_and_sub(uri: str, idx: int) -> tuple[str, str]:
    parsed = urlsplit(uri)
    scheme = parsed.scheme.upper()
    host = parsed.hostname or ""
    port = parsed.port or ""
    frag = unquote(parsed.fragment) if parsed.fragment else f"Node-{idx}"
    proto = "Hysteria2 UDP" if scheme in ("HYSTERIA2", "HY2") else f"{scheme} TCP"
    title = f"{idx}. {frag}"
    subtitle = f"{proto} {port} | {host}".strip(" |")
    return title, subtitle


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate scannable QR PNGs for proxy URIs.")
    parser.add_argument("--input", required=True, help="Text file with one URI per line.")
    parser.add_argument("--out-dir", required=True, help="Output directory for PNG files.")
    args = parser.parse_args()

    try:
        import qrcode
        from PIL import Image, ImageDraw, ImageFont
    except ImportError as exc:
        print(f"Missing dependency ({exc}). Install with: pip install qrcode[pil]", file=sys.stderr)
        return 1

    in_path = pathlib.Path(args.input)
    out_dir = pathlib.Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    uris = [
        line.strip()
        for line in in_path.read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.strip().startswith("#")
    ]
    if not uris:
        print("No URIs found in input file.", file=sys.stderr)
        return 1

    title_font = load_font(ImageFont, 26)
    sub_font = load_font(ImageFont, 17)

    for idx, uri in enumerate(uris, 1):
        title, subtitle = parse_label_and_sub(uri, idx)
        qr = qrcode.QRCode(
            version=None,
            error_correction=qrcode.constants.ERROR_CORRECT_M,
            box_size=10,
            border=4,
        )
        qr.add_data(uri)
        qr.make(fit=True)
        qr_img = qr.make_image(fill_color="black", back_color="white").convert("RGB")

        w, h = qr_img.size
        header_h = 84
        canvas = Image.new("RGB", (w, h + header_h), "white")
        draw = ImageDraw.Draw(canvas)

        tb = draw.textbbox((0, 0), title, font=title_font)
        draw.text(((w - (tb[2] - tb[0])) // 2, 16), title, fill="#111111", font=title_font)

        sb = draw.textbbox((0, 0), subtitle, font=sub_font)
        draw.text(((w - (sb[2] - sb[0])) // 2, 50), subtitle, fill="#555555", font=sub_font)

        canvas.paste(qr_img, (0, header_h))
        frag = unquote(urlsplit(uri).fragment) or f"node_{idx}"
        out_file = out_dir / f"qr_{idx}_{sanitize_filename(frag)}.png"
        canvas.save(out_file)
        print(f"Generated {out_file} ({canvas.size[0]}x{canvas.size[1]})")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
