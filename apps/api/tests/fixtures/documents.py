"""Builders for the fixture documents. Every file stays well under a few hundred KB."""

from __future__ import annotations

import io
from collections.abc import Callable
from pathlib import Path

import pillow_heif
from PIL import Image
from reportlab.lib.pagesizes import letter
from reportlab.lib.utils import ImageReader
from reportlab.pdfgen import canvas

# Registers the HEIF plugin for both reading and writing the .heic fixture.
pillow_heif.register_heif_opener()

PAGE_HEIGHT = letter[1]

BODY_LINE = "the quick brown fox jumps over the lazy dog and keeps running"


def _photo(width: int = 240, height: int = 180) -> ImageReader:
    """A small gradient bitmap standing in for a photograph or scan."""
    image = Image.new("RGB", (width, height))
    image.putdata(
        [((x * 7) % 256, (y * 5) % 256, 128) for y in range(height) for x in range(width)]
    )
    buffer = io.BytesIO()
    image.save(buffer, format="PNG")
    buffer.seek(0)
    return ImageReader(buffer)


def _write_paragraph(pdf: canvas.Canvas, x: float, top: float, lines: int, width: int) -> None:
    pdf.setFont("Helvetica", 10)
    y = top
    for index in range(lines):
        pdf.drawString(x, y, f"{index:02d} {BODY_LINE}"[:width])
        y -= 13


def text_layer_page(pdf: canvas.Canvas) -> None:
    """A plain single-column page of text."""
    pdf.setFont("Helvetica-Bold", 16)
    pdf.drawString(72, PAGE_HEIGHT - 72, "A Very Ordinary Report")
    _write_paragraph(pdf, 72, PAGE_HEIGHT - 110, lines=30, width=90)


def scanned_page(pdf: canvas.Canvas) -> None:
    """A page that is only a bitmap: no text layer at all."""
    pdf.drawImage(_photo(480, 620), 72, 100, width=460, height=600)


def two_column_page(pdf: canvas.Canvas) -> None:
    """Two text columns with a clear gutter."""
    _write_paragraph(pdf, 60, PAGE_HEIGHT - 80, lines=40, width=42)
    _write_paragraph(pdf, 330, PAGE_HEIGHT - 80, lines=40, width=42)


def build_pdf(path: Path, *pages: Callable[[canvas.Canvas], None]) -> Path:
    """A letter-size PDF, one page drawn by each of `pages` in order."""
    pdf = canvas.Canvas(str(path), pagesize=letter)
    for page in pages:
        page(pdf)
        pdf.showPage()
    pdf.save()
    return path


def build_boxed_pdf(path: Path, *pages: tuple[str | None, int]) -> Path:
    """Letter sheets written by hand, one for each CropBox and rotation given: boxes
    reportlab does not write, a CropBox off its sheet and a turn of 45 among them."""
    objects = ["<< /Type /Catalog /Pages 2 0 R >>", ""]
    kids = []
    for crop, rotation in pages:
        content = "0.9 0.2 0.2 rg 0 0 612 792 re f 0 0 1 rg 100 100 200 300 re f"
        objects.append(f"<< /Length {len(content)} >>\nstream\n{content}\nendstream")
        crop_box = f" /CropBox [{crop}]" if crop else ""
        objects.append(
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792]{crop_box}"
            f" /Rotate {rotation} /Contents {len(objects)} 0 R >>"
        )
        kids.append(f"{len(objects)} 0 R")
    objects[1] = f"<< /Type /Pages /Count {len(kids)} /Kids [{' '.join(kids)}] >>"
    data = b"%PDF-1.7\n"
    offsets = []
    for number, body in enumerate(objects, start=1):
        offsets.append(len(data))
        data += f"{number} 0 obj\n{body}\nendobj\n".encode()
    table = "".join(f"{offset:010d} 00000 n \n" for offset in offsets)
    data += (
        f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n{table}"
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{len(data)}\n%%EOF\n"
    ).encode()
    path.write_bytes(data)
    return path


def build_corrupt_pdf(path: Path) -> Path:
    path.write_bytes(b"%PDF-1.7\n" + bytes(range(256)) * 4)
    return path


def build_image(path: Path, image_format: str, size: tuple[int, int] = (320, 240)) -> Path:
    image = Image.new("RGB", size)
    width, height = size
    image.putdata(
        [((x * 3) % 256, (y * 9) % 256, 200) for y in range(height) for x in range(width)]
    )
    image.save(path, format=image_format)
    return path


def build_rotated_jpeg(path: Path, size: tuple[int, int] = (400, 200)) -> Path:
    """A landscape JPEG tagged as needing a 90 degree rotation (EXIF orientation 6)."""
    image = Image.new("RGB", size, (10, 120, 200))
    exif = image.getexif()
    exif[274] = 6
    image.save(path, format="JPEG", exif=exif)
    return path
