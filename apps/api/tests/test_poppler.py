"""Poppler wrappers, against real fixture documents.

Poppler is a real dependency of the test environment (docs/testing.md): these run actual
subprocesses, never mocks.
"""

from __future__ import annotations

import pytest
from PIL import Image

from sightread.parsing import poppler
from tests.fixtures.documents import build_boxed_pdf


async def test_pdf_info_reports_pages_and_dimensions(documents, tmp_path) -> None:
    info = await poppler.pdf_info(documents["mixed_pdf"], cwd=tmp_path)

    assert info.page_count == 3
    assert len(info.page_sizes) == 3
    assert (round(info.page_size(1).width_pt), round(info.page_size(1).height_pt)) == (612, 792)
    # Out-of-range pages fall back rather than raising.
    assert info.page_size(99) == info.page_size(1)


async def test_pdf_info_rejects_a_corrupt_file(documents, tmp_path) -> None:
    with pytest.raises(poppler.PopplerError):
        await poppler.pdf_info(documents["corrupt_pdf"], cwd=tmp_path)


async def test_render_page_stays_within_the_long_edge_budget(documents, tmp_path) -> None:
    info = await poppler.pdf_info(documents["text_pdf"], cwd=tmp_path)
    rendered = await poppler.render_page(documents["text_pdf"], 1, info.page_size(1), cwd=tmp_path)

    assert rendered.parent == tmp_path
    with Image.open(rendered) as image:
        assert max(image.size) <= poppler.MAX_RENDER_LONG_EDGE_PX
        assert max(image.size) > poppler.MAX_RENDER_LONG_EDGE_PX * 0.9


async def test_a_page_is_sized_and_rendered_by_the_same_frame(documents, tmp_path) -> None:
    info = await poppler.pdf_info(documents["framed_pdf"], cwd=tmp_path)

    # The CropBox, the CropBox turned a quarter, the sheet turned, and for the two pages
    # whose CropBox misses the sheet, the sheet.
    assert [(round(size.width_pt), round(size.height_pt)) for size in info.page_sizes] == [
        (200, 300),
        (300, 200),
        (792, 612),
        (612, 792),
        (612, 792),
    ]
    for page_no, size in enumerate(info.page_sizes, start=1):
        rendered = await poppler.render_page(documents["framed_pdf"], page_no, size, cwd=tmp_path)
        with Image.open(rendered) as image:
            # The render is the box the size came from, so its DPI holds the long edge.
            assert image.width / image.height == pytest.approx(
                size.width_pt / size.height_pt, rel=0.01
            )
            assert max(image.size) == pytest.approx(
                max(size.width_pt, size.height_pt) / 72 * poppler.render_dpi(size), abs=1
            )
            assert max(image.size) <= poppler.MAX_RENDER_LONG_EDGE_PX


async def test_only_a_quarter_turn_exchanges_a_pages_sides(tmp_path) -> None:
    # A turn of 45 turns nothing, and a sliver of a CropBox, which pdfinfo prints as
    # `1e-05`, keeps its place in the list: the page after it has its own size.
    path = build_boxed_pdf(
        tmp_path / "odd.pdf",
        ("100 100 300 400", 45),
        ("100 100 100.00001 400", 0),
        ("100 100 400 300", 180),
    )
    info = await poppler.pdf_info(path, cwd=tmp_path)

    assert [(round(size.width_pt), round(size.height_pt)) for size in info.page_sizes] == [
        (200, 300),
        (0, 300),
        (300, 200),
    ]
    rendered = await poppler.render_page(path, 1, info.page_size(1), cwd=tmp_path)
    with Image.open(rendered) as image:
        assert image.width / image.height == pytest.approx(200 / 300, rel=0.01)


async def test_a_child_that_overruns_its_timeout_is_killed(documents, tmp_path) -> None:
    info = await poppler.pdf_info(documents["text_pdf"], cwd=tmp_path)
    with pytest.raises(poppler.PopplerTimeout):
        await poppler.render_page(
            documents["text_pdf"], 1, info.page_size(1), cwd=tmp_path, timeout=0.0005
        )


async def test_a_cancelled_render_kills_and_reaps_its_child(tmp_path, monkeypatch) -> None:
    import asyncio

    children = []
    started = asyncio.Event()
    real = asyncio.create_subprocess_exec

    async def spying(*args, **kwargs):
        process = await real(*args, **kwargs)
        children.append(process)
        started.set()
        return process

    monkeypatch.setattr(poppler.asyncio, "create_subprocess_exec", spying)
    running = asyncio.ensure_future(poppler._run(["sleep", "30"], cwd=tmp_path, timeout=60))
    await started.wait()
    running.cancel()
    with pytest.raises(asyncio.CancelledError):
        await running
    # Killed and reaped before the cancel went on: not left rendering outside the slot.
    assert children[0].returncode is not None


def test_render_dpi_scales_with_page_size() -> None:
    letter_dpi = poppler.render_dpi(poppler.PageSize(612, 792))
    poster_dpi = poppler.render_dpi(poppler.PageSize(1728, 2592))

    assert poster_dpi < letter_dpi <= poppler.MAX_RENDER_DPI
    assert 792 / 72 * letter_dpi <= poppler.MAX_RENDER_LONG_EDGE_PX
