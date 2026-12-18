"""A document taken out of Ema Paper (docs/api.md § `GET /api/library/documents/{id}/export`):
its text alone as `.md`, or a `.zip` of the text and every picture it names, each link to one
a path relative to the text that leads to the picture once the archive is unpacked.

No upstream traffic: the parses are rows and the crops files written here (docs/testing.md
§ Cost safety).
"""

from __future__ import annotations

import io
import re
import uuid
import zipfile
from pathlib import Path

from httpx import AsyncClient, Response

from sightread.db.models import Document, Job
from sightread.workspace.export import find_pictures, stream_export
from tests.chat_helpers import seed_document
from tests.factories import job_row
from tests.helpers import account_client
from tests.library_helpers import (
    image_bytes,
    insert_image,
    trash,
    upload,
    write_content,
    written_document,
)

# Every image link a markdown editor would follow.
IMAGE_LINK = re.compile(r"!\[[^\]\n]*\]\(([^)\s]+)\)")


async def _document_job(client: AsyncClient, document_id: int) -> Job:
    async with client.app.state.sessionmaker() as db:
        document = await db.get(Document, document_id)
        return await db.get(Job, document.job_id)


def _crop(client: AsyncClient, job_id: uuid.UUID, name: str, data: bytes) -> None:
    """A stored crop of `job_id`'s parse, as the worker would have written it."""
    crop = Path(client.app.state.settings.figures_dir) / str(job_id) / name
    crop.parent.mkdir(parents=True, exist_ok=True)
    crop.write_bytes(data)


def _unpacked(response: Response, into: Path) -> tuple[str, Path]:
    """The archive unpacked into `into` as a reader's unzip would: its one text and where it
    stands."""
    with zipfile.ZipFile(io.BytesIO(response.content)) as bundle:
        assert bundle.testzip() is None
        bundle.extractall(into)
    [text] = [path for path in into.iterdir() if path.suffix == ".md"]
    return text.read_text(), text


async def test_a_document_with_no_picture_downloads_as_its_edited_text(writer) -> None:
    created = await written_document(writer, "Draft", None, "# Draft\n\nFirst.\n")
    await write_content(writer, created["id"], "# Draft\n\nEdited.\n")

    response = await writer.get(f"/api/library/documents/{created['id']}/export")

    assert response.status_code == 200, response.text
    assert response.headers["content-type"] == "text/markdown; charset=utf-8"
    assert response.headers["content-disposition"].startswith('attachment; filename="Draft.md"')
    assert response.headers["cache-control"] == "private, no-store"
    assert response.text == "# Draft\n\nEdited.\n"


async def test_the_pictures_go_with_the_text_and_every_link_leads_to_one(
    writer, documents, tmp_path
) -> None:
    markdown = (
        "<!-- page: 1 -->\n\n# Results\n\n"
        "![fig1](sightread://p1/10,20,30,40)\n"
        "Figure 1: kept\n\n"
        # The same figure twice is one file.
        "![fig1](sightread://p1/10,20,30,40)\n\n"
        # A box written loosely names the crop its cleaned box names.
        "![fig2](sightread://p2/50 , 60, 70 ,1200 )\n"
        "Figure 2: also kept\n\n"
        "![fig3](sightread://p2/100,100,200,200)\n"
        "Figure 3: its crop failed\n\n"
        "![remote](https://example.com/chart.png)\n"
    )
    document_id = await seed_document(writer, writer.user_id, markdown=markdown)
    job = await _document_job(writer, document_id)
    crop = documents["png"].read_bytes()
    _crop(writer, job.id, "p1_10_20_30_40.png", crop)
    _crop(writer, job.id, "p2_50_60_70_1000.png", crop)
    inserted = await insert_image(writer, document_id, image_bytes("PNG"))
    image_path = inserted.json()["path"]
    content = (await writer.get(f"/api/library/documents/{document_id}/content")).json()
    await write_content(
        writer,
        document_id,
        content["markdown"]
        + f"\n![drawn]({image_path})\n\n![gone](figures/img-0123456789abcdef.png)\n",
    )

    response = await writer.get(f"/api/library/documents/{document_id}/export")

    assert response.status_code == 200, response.text
    assert response.headers["content-type"] == "application/zip"
    assert response.headers["content-disposition"].startswith('attachment; filename="paper.zip"')
    assert response.headers["cache-control"] == "private, no-store"
    with zipfile.ZipFile(io.BytesIO(response.content)) as bundle:
        assert sorted(bundle.namelist()) == sorted(
            ["paper.md", "figures/p1_10_20_30_40.png", "figures/p2_50_60_70_1000.png", image_path]
        )
    text, path = _unpacked(response, tmp_path / "unpacked")
    assert "sightread://" not in text
    assert text.count("![fig1](figures/p1_10_20_30_40.png)") == 2
    assert "![fig2](figures/p2_50_60_70_1000.png)" in text
    # A picture with nothing stored leaves the text; its caption stays.
    assert "fig3" not in text and "Figure 3: its crop failed" in text
    assert "gone" not in text
    # The reader's own link is theirs.
    assert "![remote](https://example.com/chart.png)" in text
    for link in IMAGE_LINK.findall(text):
        if link.startswith("https://"):
            continue
        assert not Path(link).is_absolute()
        assert (path.parent / link).is_file(), link
    assert (path.parent / "figures" / "p1_10_20_30_40.png").read_bytes() == crop


async def test_a_crop_of_an_earlier_parse_of_the_same_original_goes_with_it(
    writer, documents
) -> None:
    document_id = await seed_document(
        writer, writer.user_id, markdown="![fig1](sightread://p1/10,20,30,40)\n"
    )
    job = await _document_job(writer, document_id)
    async with writer.app.state.sessionmaker() as db:
        earlier = job_row(writer.user_id, sha256=job.sha256)
        db.add(earlier)
        await db.commit()
    _crop(writer, earlier.id, "p1_10_20_30_40.png", documents["png"].read_bytes())

    response = await writer.get(f"/api/library/documents/{document_id}/export")

    assert response.headers["content-type"] == "application/zip"
    with zipfile.ZipFile(io.BytesIO(response.content)) as bundle:
        assert bundle.read("paper.md").decode() == "![fig1](figures/p1_10_20_30_40.png)\n"
        assert bundle.read("figures/p1_10_20_30_40.png") == documents["png"].read_bytes()


async def test_with_no_picture_stored_the_text_alone_holds_no_dead_link(writer) -> None:
    # A page no crop can have, however long, names nothing rather than failing the export.
    markdown = (
        "Before\n\n![fig1](sightread://p1/10,20,30,40)\nCaption\n\n"
        f"![fig9](sightread://p{'9' * 5000}/1,1,2,2)\nAfter\n"
    )
    document_id = await seed_document(writer, writer.user_id, markdown=markdown)

    response = await writer.get(f"/api/library/documents/{document_id}/export")

    assert response.status_code == 200, response.text
    assert response.headers["content-type"] == "text/markdown; charset=utf-8"
    assert response.headers["content-disposition"].startswith('attachment; filename="paper.md"')
    assert response.text == "Before\n\n\nCaption\n\n\nAfter\n"


def test_a_picture_gone_before_it_is_sent_leaves_the_text(tmp_path) -> None:
    figures_dir = tmp_path / "figures"
    job_id = uuid.uuid4()
    (figures_dir / str(job_id)).mkdir(parents=True)
    for name in ("p1_10_20_30_40.png", "p2_10_20_30_40.png"):
        (figures_dir / str(job_id) / name).write_bytes(b"png")
    markdown = "![a](sightread://p1/10,20,30,40)\n![b](sightread://p2/10,20,30,40)\n"
    crops, images = find_pictures(
        markdown, root=tmp_path / "root", document_id=1, figures_dir=figures_dir, parses=[job_id]
    )
    assert sorted(crops) == ["p1_10_20_30_40.png", "p2_10_20_30_40.png"] and images == []
    # Removed between the look and the send, as a re-convert's sweep may.
    (figures_dir / str(job_id) / "p2_10_20_30_40.png").unlink()

    archive = b"".join(
        stream_export(
            markdown,
            text_name="paper.md",
            crops=crops,
            images=images,
            root=tmp_path / "root",
            document_id=1,
        )
    )

    with zipfile.ZipFile(io.BytesIO(archive)) as bundle:
        assert bundle.namelist() == ["figures/p1_10_20_30_40.png", "paper.md"]
        assert bundle.read("paper.md").decode() == "![a](figures/p1_10_20_30_40.png)\n\n"


async def test_only_a_live_document_of_the_callers_exports(writer, make_client) -> None:
    kept = await upload(writer, "data.csv", b"a,b\n1,2\n", "text/csv")
    assert kept.status_code == 201, kept.text
    # A file has no text to export: its bytes are `…/file`.
    assert (
        await writer.get(f"/api/library/documents/{kept.json()['id']}/export")
    ).status_code == 404

    created = await written_document(writer, "Draft", None, "text\n")
    stranger = await account_client(make_client)
    assert (await stranger.get(f"/api/library/documents/{created['id']}/export")).status_code == 404

    assert (await trash(writer, "documents", created["id"])).status_code == 200
    assert (await writer.get(f"/api/library/documents/{created['id']}/export")).status_code == 404
