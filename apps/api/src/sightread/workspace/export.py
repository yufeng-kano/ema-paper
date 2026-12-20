"""A document taken out of Ema Paper as one download (docs/api.md
§ `GET /api/library/documents/{id}/export`).

The text is the document's `doc.md`. Every picture it names — a figure placeholder's crop,
an inserted image — goes with it under `figures/`, and every link to one becomes a path
relative to the text, so the archive unpacks into a folder any markdown editor opens as it
is. A picture with nothing stored is taken out of the text rather than left as a link that
leads nowhere, and no placeholder keeps its `sightread://` address: nothing outside Ema
Paper reads one.

The archive is written as it is sent, a picture at a time: nothing is copied to disk and
nothing held whole in memory, however many pictures the text names.
"""

from __future__ import annotations

import itertools
import os
import re
import time
import uuid
import zipfile
from collections.abc import Collection, Iterator, Sequence
from pathlib import Path
from typing import BinaryIO

from ..parsing.figures import CROP_CHUNK_BYTES, Bbox, crop_name
from ..parsing.markdown import PLACEHOLDER_RE, match_bbox
from .documents import open_image
from .layout import FIGURES_DIR, images_dir

# An inserted image's link, named as the store names it (docs/workspace.md § Inserted
# images) — the viewer's own pattern (app/lib/markdown.ts), wherever on a line it stands.
IMAGE_LINK_RE = re.compile(
    r"!\[[^\]\n]*\]\(\s*" + FIGURES_DIR + r"/(?P<name>img-[0-9a-f]{16}\.(?:png|jpg))\s*\)"
)

# The most digits a placeholder's page or coordinate may have and still name a crop, as
# the figure route's own path caps a coordinate (`parse_bbox_path`).
NUMBER_DIGITS_MAX = 5


def _figure(match: re.Match[str]) -> tuple[int, Bbox] | None:
    """The page and cleaned box a placeholder names, as the figure route reads them; None
    for a page or a box no crop can have."""
    if any(
        len(match[group].lstrip("-")) > NUMBER_DIGITS_MAX
        for group in ("page", "ymin", "xmin", "ymax", "xmax")
    ):
        return None
    bbox = match_bbox(match)
    page = int(match["page"])
    return None if bbox is None or page < 1 else (page, bbox)


def find_pictures(
    markdown: str,
    *,
    root: Path,
    document_id: int,
    figures_dir: Path,
    parses: Sequence[uuid.UUID],
) -> tuple[dict[str, Path], list[str]]:
    """The pictures the text names that are stored: each crop by its name, read from the
    first of `parses` that holds it — the document's own parse, then earlier parses of the
    same original, newest first, as the figure route looks — and the inserted images by
    name. Each directory is listed once, whatever the text holds; every parse here is
    finished, so its crops are under its own name (docs/parsing.md § Figure crops)."""
    wanted = {
        crop_name(*figure)
        for match in PLACEHOLDER_RE.finditer(markdown)
        if (figure := _figure(match)) is not None
    }
    crops: dict[str, Path] = {}
    for job_id in parses:
        directory = figures_dir / str(job_id)
        try:
            held = set(os.listdir(directory))
        except OSError:
            continue  # no crop was stored for this parse
        for name in (wanted & held) - crops.keys():
            crops[name] = directory / name
    try:
        stored = set(os.listdir(images_dir(root) / str(document_id)))
    except OSError:
        stored = set()
    images = sorted({match["name"] for match in IMAGE_LINK_RE.finditer(markdown)} & stored)
    return crops, images


def export_text(markdown: str, kept: Collection[str]) -> str:
    """The text as it leaves: a placeholder whose crop is in `kept` names it under
    `figures/`, an inserted image in `kept` keeps its link, and every other picture of
    Ema Paper's is taken out, the rest of its line kept."""

    def relative(match: re.Match[str]) -> str:
        figure = _figure(match)
        name = None if figure is None else crop_name(*figure)
        return f"![{match['alt']}]({FIGURES_DIR}/{name})" if name in kept else ""

    text = PLACEHOLDER_RE.sub(relative, markdown)
    return IMAGE_LINK_RE.sub(lambda match: match[0] if match["name"] in kept else "", text)


class _Sent:
    """What the archive has written since it was last sent: a stream with no position, so
    the zip describes each entry after its data and is written straight through."""

    def __init__(self) -> None:
        self.parts: list[bytes] = []

    def write(self, data: bytes) -> int:
        self.parts.append(bytes(data))
        return len(data)

    def flush(self) -> None:
        pass

    def take(self) -> bytes:
        data = b"".join(self.parts)
        self.parts.clear()
        return data


def _open_crop(path: Path) -> BinaryIO | None:
    """A crop `find_pictures` found, open for reading; None once it is gone."""
    try:
        return path.open("rb")
    except OSError:
        return None


def stream_export(
    markdown: str,
    *,
    text_name: str,
    crops: dict[str, Path],
    images: Sequence[str],
    root: Path,
    document_id: int,
) -> Iterator[bytes]:
    """The zip of the text and its pictures, in chunks as it is written: each picture under
    `figures/`, then the text as `text_name` at the top — last, so a picture that could not
    be read after all is taken out of it rather than linked.

    Every entry is deflated, at the fastest level: an entry written before its size is
    known is described after its data, and some unzip tools read that only of a deflated
    entry. A reader that stops reading closes the generator, and with it the open picture.
    """
    stamp = time.localtime()[:6]

    def entry_info(name: str) -> zipfile.ZipInfo:
        """An entry dated now and readable by all, as a file saved on the reader's own disk
        is; a bare name would be dated 1980 and unpack readable by its owner alone."""
        info = zipfile.ZipInfo(name, date_time=stamp)
        info.compress_type = zipfile.ZIP_DEFLATED
        # The level under its name in Python 3.12, the image's; from 3.13 on the public
        # `compress_level` is the same attribute and this name stays as its alias.
        info._compresslevel = 1
        info.external_attr = 0o644 << 16
        return info

    sent = _Sent()
    kept: set[str] = set()
    with zipfile.ZipFile(sent, "w") as bundle:
        # Lazily, so one picture is open at a time however many the text names.
        found = itertools.chain(
            ((name, _open_crop(path)) for name, path in crops.items()),
            ((name, open_image(root, document_id, name)) for name in images),
        )
        for name, handle in found:
            if handle is None:
                continue  # gone since it was found
            with handle, bundle.open(entry_info(f"{FIGURES_DIR}/{name}"), "w") as entry:
                while chunk := handle.read(CROP_CHUNK_BYTES):
                    entry.write(chunk)
                    if written := sent.take():  # deflate holds some back
                        yield written
            kept.add(name)
        bundle.writestr(entry_info(text_name), export_text(markdown, kept))
    yield sent.take()
