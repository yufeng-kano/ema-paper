"""Poppler subprocess wrappers — the only module that spawns Poppler (docs/parsing.md).

Every call is a short-lived child process with a timeout, no shell, and a working
directory pinned to the job's own directory, so a hostile document can at worst kill its
own child. Callers get typed results and scope failures to the page that produced them.
"""

from __future__ import annotations

import asyncio
import re
from dataclasses import dataclass
from pathlib import Path

PDFINFO = "pdfinfo"
PDFTOPPM = "pdftoppm"
PDFTOTEXT = "pdftotext"

# Per-call ceiling (docs/parsing.md: default 60 s/page).
DEFAULT_TIMEOUT_SECONDS = 60.0

# Rendered pages stay under this long edge; larger images destabilise VLM detection.
MAX_RENDER_LONG_EDGE_PX = 2000
MIN_RENDER_DPI = 36
MAX_RENDER_DPI = 300

# `pdfinfo -f 1 -l N` prints one size line per page. The upper bound only caps how many
# size lines we ask for; `page_count` still comes from the document's own "Pages:" line.
PAGE_SIZE_LIST_LIMIT = 100_000

_PAGES_RE = re.compile(r"^Pages:\s+(\d+)$", re.MULTILINE)
# pdfinfo prints a size with `%g`, so a sliver of a box comes as `1e-05`.
_PAGE_SIZE_RE = re.compile(r"^Page\s+(\d+) size:\s+([\d.e+-]+) x ([\d.e+-]+) pts", re.MULTILINE)
_PAGE_ROTATION_RE = re.compile(r"^Page\s+(\d+) rot:\s+(\d+)", re.MULTILINE)
_MEDIA_BOX_RE = re.compile(
    r"^Page\s+(\d+) MediaBox:\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)\s+(-?[\d.]+)$",
    re.MULTILINE,
)


class PopplerError(Exception):
    """A Poppler child failed. The message never carries document content."""


class PopplerTimeout(PopplerError):
    pass


@dataclass(frozen=True)
class PageSize:
    """A page as a viewer shows it: its CropBox, turned by its rotation. `crop_box` is
    false for a page whose CropBox misses its sheet, which is its MediaBox instead
    (docs/parsing.md § The page frame)."""

    width_pt: float
    height_pt: float
    crop_box: bool = True


@dataclass(frozen=True)
class PdfInfo:
    page_count: int
    page_sizes: tuple[PageSize, ...]

    def page_size(self, page_no: int) -> PageSize:
        """Size of a 1-based page, falling back to the first page for oversized documents."""
        if 1 <= page_no <= len(self.page_sizes):
            return self.page_sizes[page_no - 1]
        return self.page_sizes[0]


async def _run(
    args: list[str], *, cwd: Path, timeout: float, pass_fds: tuple[int, ...] = ()
) -> bytes:
    """Run a Poppler tool and return stdout; kill the child if it overruns the timeout.
    `pass_fds` lets a caller hand the tool an already-open file as `/proc/self/fd/N`."""
    try:
        process = await asyncio.create_subprocess_exec(
            *args,
            cwd=str(cwd),
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            pass_fds=pass_fds,
        )
    except OSError as exc:  # Poppler not installed on this host.
        raise PopplerError(f"could not start {args[0]}") from exc

    try:
        stdout, stderr = await asyncio.wait_for(process.communicate(), timeout=timeout)
    except TimeoutError as exc:
        process.kill()
        await process.wait()
        raise PopplerTimeout(f"{args[0]} timed out after {timeout:.0f}s") from exc
    except asyncio.CancelledError:
        # The caller gave up (a turn cancelled, a request dropped): the child is killed
        # and reaped before the cancel goes on, never left rendering outside whatever
        # slot the caller held (docs/chat.md § Tools).
        process.kill()
        await process.wait()
        raise
    finally:
        # Close the child's pipes here rather than leaving them to garbage collection,
        # which can run after the event loop that owns them is already gone.
        process._transport.close()

    if process.returncode != 0:
        # Poppler's stderr is diagnostic ("Syntax Error: ..."), never document text.
        detail = stderr.decode("utf-8", "replace").strip().splitlines()
        last = detail[-1] if detail else f"exit {process.returncode}"
        raise PopplerError(f"{args[0]} failed: {last}")
    return stdout


async def pdf_info(
    pdf_path: Path,
    *,
    cwd: Path,
    timeout: float = DEFAULT_TIMEOUT_SECONDS,
    pass_fds: tuple[int, ...] = (),
) -> PdfInfo:
    """Page count and per-page dimensions. Raises `PopplerError` for unreadable files."""
    stdout = await _run(
        [PDFINFO, "-box", "-f", "1", "-l", str(PAGE_SIZE_LIST_LIMIT), str(pdf_path)],
        cwd=cwd,
        timeout=timeout,
        pass_fds=pass_fds,
    )
    text = stdout.decode("utf-8", "replace")

    pages_match = _PAGES_RE.search(text)
    if pages_match is None:
        raise PopplerError("pdfinfo reported no page count")
    page_count = int(pages_match.group(1))

    # pdfinfo prints the CropBox's size before the rotation, and the rotation on a line of
    # its own. Only a quarter turn exchanges the sides: Poppler and pdf.js turn a page by
    # nothing else.
    sideways = {page for page, turn in _PAGE_ROTATION_RE.findall(text) if turn in ("90", "270")}
    sheets = {
        page: (abs(float(x1) - float(x0)), abs(float(y1) - float(y0)))
        for page, x0, y0, x1, y1 in _MEDIA_BOX_RE.findall(text)
    }
    sizes = []
    for page, width, height in _PAGE_SIZE_RE.findall(text):
        frame = (float(width), float(height))
        crop_box = min(frame) > 0
        if not crop_box:
            frame = sheets.get(page, frame)
        if page in sideways:
            frame = frame[::-1]
        sizes.append(PageSize(width_pt=frame[0], height_pt=frame[1], crop_box=crop_box))
    if not sizes:
        raise PopplerError("pdfinfo reported no page dimensions")
    return PdfInfo(page_count=page_count, page_sizes=tuple(sizes))


def render_dpi(size: PageSize) -> int:
    """DPI that keeps the rendered long edge at or under `MAX_RENDER_LONG_EDGE_PX`."""
    long_edge_pt = max(size.width_pt, size.height_pt)
    if long_edge_pt <= 0:
        return MIN_RENDER_DPI
    dpi = int(MAX_RENDER_LONG_EDGE_PX * 72 / long_edge_pt)
    return max(MIN_RENDER_DPI, min(MAX_RENDER_DPI, dpi))


async def render_page(
    pdf_path: Path,
    page_no: int,
    size: PageSize,
    *,
    cwd: Path,
    crop_box: bool = True,
    timeout: float = DEFAULT_TIMEOUT_SECONDS,
    pass_fds: tuple[int, ...] = (),
) -> Path:
    """Render one page to PNG inside `cwd` and return the file path. The render is the box
    `size` measures; `crop_box=False` renders the MediaBox whatever that box is, for a job
    queued before the two were one (docs/parsing.md § The page frame)."""
    target = cwd / f"page-{page_no}"
    await _run(
        [
            PDFTOPPM,
            "-q",
            "-png",
            *(["-cropbox"] if crop_box and size.crop_box else []),
            "-r",
            str(render_dpi(size)),
            "-f",
            str(page_no),
            "-l",
            str(page_no),
            "-singlefile",
            str(pdf_path),
            str(target),
        ],
        cwd=cwd,
        timeout=timeout,
        pass_fds=pass_fds,
    )
    rendered = target.with_suffix(".png")
    if not rendered.exists():
        raise PopplerError(f"pdftoppm wrote no image for page {page_no}")
    return rendered


async def pdf_text(
    pdf_path: Path, *, cwd: Path, timeout: float, max_bytes: int
) -> tuple[bytes, bool]:
    """The PDF's text layer as UTF-8, read from the child's pipe up to `max_bytes`, and
    whether it went on past them. A small PDF can hold text far past its own size, so the
    child is stopped at the cap rather than drained: the rest is never read, held or
    written anywhere (the chat composer's attachments, docs/parsing.md)."""
    try:
        process = await asyncio.create_subprocess_exec(
            PDFTOTEXT,
            "-q",
            "-enc",
            "UTF-8",
            str(pdf_path),
            "-",
            cwd=str(cwd),
            stdout=asyncio.subprocess.PIPE,
            # Silent under `-q`; a pipe nobody read would stall the child once full.
            stderr=asyncio.subprocess.DEVNULL,
        )
    except OSError as exc:  # Poppler not installed on this host.
        raise PopplerError(f"could not start {PDFTOTEXT}") from exc

    async def collect() -> tuple[bytes, int | None]:
        assert process.stdout is not None
        try:
            # One byte past the cap says whether the text goes on.
            data = await process.stdout.readexactly(max_bytes + 1)
        except asyncio.IncompleteReadError as short:
            # The text ended within the cap: the child's own exit says how it went.
            return short.partial, await process.wait()
        return data[:max_bytes], None

    try:
        data, returncode = await asyncio.wait_for(collect(), timeout=timeout)
    except TimeoutError as exc:
        raise PopplerTimeout(f"{PDFTOTEXT} timed out after {timeout:.0f}s") from exc
    finally:
        if process.returncode is None:
            # Past the cap, over the timeout, or the caller gave up: the child goes with
            # the call, killed and reaped, never left running outside it.
            process.kill()
            await process.wait()
        process._transport.close()
    if returncode is not None and returncode != 0:
        raise PopplerError(f"{PDFTOTEXT} failed: exit {returncode}")
    return data, returncode is None
