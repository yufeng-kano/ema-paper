"""Data plane `/v1/*` (docs/api.md).

Thin by design: this module validates the request, puts the bytes on disk, and hands the
work to `jobs`. It never parses a document and never talks to a model itself.

A parse here is the parse a Files upload gets (docs/api.md § POST /v1/parse): checked, its
reading copy returned as `markdown`, its crops served, a failed one retried and one in
flight joined — so the connector, whose commands are these routes, behaves as the web does.

The library here is the control plane's reads and its two saves on a data-plane credential
(docs/api.md § The library on the data plane): the same functions, a different door. A parse
filed into Files is the library's own upload filing, `library.file_parse` (docs/mcp.md
§ Filing into Files). Organizing it — `POST /v1/library/<tool>` — runs the connector's
organizing tools, `workspace.organize`, under the locks a route takes (docs/mcp.md § The
organizing tools).
"""

from __future__ import annotations

import uuid
from collections.abc import AsyncIterator
from pathlib import Path

from fastapi import APIRouter, Query, Request, Response, status
from fastapi.responses import JSONResponse, PlainTextResponse, StreamingResponse
from pydantic import BaseModel, Field, TypeAdapter, ValidationError
from sqlalchemy import inspect, select
from starlette.datastructures import FormData

from ..agents import PARSE
from ..auth.deps import (
    AppSettings,
    BearerUser,
    DbSession,
    DocumentReader,
    DocumentWriter,
    JobReader,
    LibraryUser,
    TicketJobId,
    UploaderCaller,
)
from ..billing import ledger
from ..body_limit import is_multipart
from ..db.models import FILE_KIND, MARKDOWN_KIND, Document, Folder, Job, Result, User
from ..errors import ApiError
from ..jobs import events
from ..jobs.intake import (
    PDF_MEDIA_TYPE,
    base64_chunks,
    cached_payload,
    retry_filed_parse,
    submit_parse,
    upload_chunks,
)
from ..jobs.runner import result_payload
from ..upstream.client import agent_models
from ..workspace import documents as workspace_documents
from ..workspace import filing, git, organize
from ..workspace.layout import user_root
from ..workspace.locks import backup_shared, workspace_lock
from . import library
from .multipart import capped_form, form_file

router = APIRouter(prefix="/v1", tags=["data"])

SSE_MEDIA_TYPE = "text/event-stream"
# A folder path's own bound, as a name has one: room for a deep tree of long names.
FOLDER_PATH_MAX = 2048


class ParseJson(BaseModel):
    """JSON fallback for clients that cannot post multipart (docs/api.md § POST /v1/parse)."""

    source: str = Field(min_length=1)
    filename: str = Field(default="upload", max_length=512)
    media_type: str = Field(default=PDF_MEDIA_TYPE, max_length=128)
    model: str | None = Field(default=None, max_length=255)
    pages: str | None = Field(default=None, max_length=255)
    force: bool = False
    retry: bool = False
    folder: str | None = Field(default=None, max_length=FOLDER_PATH_MAX)


@router.get("/models")
async def list_models(user: BearerUser, settings: AppSettings):
    """The models a parse may run (docs/api.md § GET /v1/models)."""
    return {"data": await agent_models(settings, PARSE.name)}


# --- parse ----------------------------------------------------------------------------


def _form_value(form, field: str) -> str | None:
    value = form.get(field)
    return value.strip() if isinstance(value, str) and value.strip() else None


def _form_flag(form, field: str) -> bool:
    """A bool form field read as the JSON body reads it; anything else is a 400, never a
    quiet false that would start a parse the caller did not ask for (docs/api.md)."""
    value = _form_value(form, field)
    if value is None:
        return False
    try:
        return TypeAdapter(bool).validate_python(value)
    except ValidationError as exc:
        raise ApiError(400, "invalid_request", f"'{field}' must be true or false") from exc


def _cached_response(result: Result, wants_stream: bool, document_id: int | None) -> Response:
    payload = cached_payload(result)

    async def single_event() -> AsyncIterator[str]:
        yield events.sse(events.DONE, payload)

    if wants_stream:
        return StreamingResponse(single_event(), media_type=SSE_MEDIA_TYPE)
    # A filed parse names its Files document in the JSON answers, never in the stream,
    # whose `done` event is the result as every parse's is (docs/api.md § POST /v1/parse).
    if document_id is not None:
        payload["document_id"] = document_id
    return JSONResponse(payload)


@router.post("/parse")
async def parse(request: Request, caller: UploaderCaller, db: DbSession, settings: AppSettings):
    """Accept a document, dedup it, and queue the parse (docs/api.md § POST /v1/parse).

    Transport only: reading the body is this route's job, the intake sequence behind it is
    `jobs.intake` (docs/project-structure.md). An upload ticket is spent by that same
    intake transaction, so a request refused before a job exists keeps it usable; a filing
    refused after it gives the ticket back (`library.file_parse`), and a Files document's
    retry spends it in the commit that requeues the parse (`intake.retry_filed_parse`).
    """
    content_type = request.headers.get("content-type", "")
    wants_stream = SSE_MEDIA_TYPE in request.headers.get("accept", "")
    # Cheap rejection before a byte is read; the streaming copy below enforces the real
    # cap for requests that declare no length. Base64 inflates by a third, hence the slack.
    declared_length = request.headers.get("content-length", "")
    if declared_length.isdigit() and int(declared_length) > settings.upload_max_bytes * 2:
        raise ApiError(413, "invalid_request", "The upload exceeds UPLOAD_MAX_BYTES")
    # Authentication's transaction ends before the body: no pooled connection waits on the
    # client while it arrives (docs/api.md § Database connections). A commit, not a
    # rollback, so the caller's user and ticket stay loaded.
    await db.commit()

    form: FormData | None = None
    try:
        if is_multipart(content_type):
            # A bounded stream, not `request.form()`'s: the parser spools each file part to
            # disk as it arrives, so a request that declares no length would otherwise be
            # written out in full before `store_upload` could refuse it.
            form = await capped_form(request, settings.upload_max_bytes)
            upload = form_file(form)
            filename = upload.filename or "upload"
            media_type = upload.content_type or ""
            model, pages, force, retry, folder = (
                _form_value(form, "model"),
                _form_value(form, "pages"),
                _form_flag(form, "force"),
                _form_flag(form, "retry"),
                _form_value(form, "folder"),
            )
            if folder is not None and len(folder) > FOLDER_PATH_MAX:
                raise ApiError(400, "invalid_request", "'folder' is too long")
            chunks = upload_chunks(upload)
        else:
            try:
                body = ParseJson.model_validate(await request.json())
            except ValueError as exc:
                raise ApiError(
                    400, "invalid_request", "Body must be multipart/form-data or JSON with 'source'"
                ) from exc
            filename, media_type = body.filename, body.media_type
            model, pages, force, retry = body.model, body.pages, body.force, body.retry
            folder = body.folder.strip() if body.folder and body.folder.strip() else None
            chunks = base64_chunks(body.source)

        # Primitives first: an intake that rolls back expires the rows the request resolved.
        user_id = caller.user.id
        ticket = caller.ticket
        ticket_id = None if ticket is None else ticket.id
        # Where the parse goes (docs/mcp.md § Filing into Files): a ticket's destination was
        # chosen when the parse tool minted it; a durable credential names one with `folder`.
        filed, folder_id = False, None
        if ticket is not None:
            if folder is not None:
                raise ApiError(
                    400,
                    "invalid_request",
                    "An upload ticket files where the parse tool's `folder` said: call parse with "
                    "`folder` for a ticket that files there, and send no 'folder' field",
                )
            filed, folder_id = ticket.into_library, ticket.folder_id
            if filed and retry:
                raise ApiError(
                    400,
                    "invalid_request",
                    "'retry' resumes a parse where it is, Files included, and files nothing: call "
                    "parse without `folder` for the retry's ticket",
                )
        elif folder is not None:
            if retry:
                raise ApiError(
                    400,
                    "invalid_request",
                    "'retry' resumes a parse where it is; send it without 'folder'",
                )
            filed = True

        document_id = None
        if filed:
            if pages is not None:
                raise ApiError(
                    400,
                    "invalid_request",
                    "A parse filed into Files covers every page: without 'pages' every page is "
                    "parsed and charged, unless that whole document was parsed before; or parse "
                    "it without a folder",
                )
            if folder is not None:
                folder_id = (await filing.find_or_make_folder_path(db, settings, user_id, folder))[
                    "id"
                ]
                # Read again: a folder insert that retried rolled back, expiring the caller's row.
                await db.refresh(caller.user)
            elif folder_id is not None and not await filing.folder_exists(db, user_id, folder_id):
                raise ApiError(
                    404,
                    "invalid_request",
                    "The folder this ticket files into is in the Trash: call parse again with "
                    "another folder",
                )
            # The library's own filing, as a Files upload with converting on: the original
            # kept, the row named after the file — and the same parse already in the folder
            # is answered as it is, so a command run again files no twin.
            submission, row = await library.file_parse(
                chunks,
                filename,
                media_type,
                user=caller.user,
                folder_id=folder_id,
                db=db,
                settings=settings,
                model=model,
                force=force,
                ticket=ticket,
                reuse_filed=True,
            )
            document_id = row.id
            # A filing that retried its insert rolled back, which expires what intake answered.
            for answered in (submission.job, submission.cached):
                if answered is not None and inspect(answered).expired:
                    await db.refresh(answered)
        else:
            submission = await submit_parse(
                db,
                settings,
                user=caller.user,
                chunks=chunks,
                media_type=media_type,
                filename=filename,
                model=model,
                pages=pages,
                force=force,
                ticket=ticket,
                retry=retry,
            )
        if submission.library_retry is not None:
            retried = await retry_filed_parse(
                db,
                settings,
                user_id=user_id,
                ticket_id=ticket_id,
                job_id=submission.library_retry,
                model=model,
            )
            # Read as the requeue left it: the session still holds the row as it failed.
            submission.job = (
                await db.execute(
                    select(Job).where(Job.id == retried).execution_options(populate_existing=True)
                )
            ).scalar_one()
        if submission.cached is not None:
            return _cached_response(submission.cached, wants_stream, document_id)

        job = submission.job
        if wants_stream:
            return await _job_stream(request, db, settings, job.id)
        accepted = {"job_id": str(job.id), "status": job.status}
        if document_id is not None:
            accepted["document_id"] = document_id
        return JSONResponse(accepted, status_code=status.HTTP_202_ACCEPTED)
    finally:
        # The form spools its file part to a temporary file; it is this route's to close.
        if form is not None:
            await form.close()


# --- job reads ------------------------------------------------------------------------


async def _job_stream(
    request: Request, db: DbSession, settings: AppSettings, job_id: uuid.UUID
) -> StreamingResponse:
    """A job's progress stream. The request's session is done: the stream opens its own,
    and one that lasts the whole parse must not hold a pool connection with it
    (docs/jobs.md § Progress)."""
    await db.close()
    return StreamingResponse(
        events.stream_job_events(request.app.state.sessionmaker, settings.database_url, job_id),
        media_type=SSE_MEDIA_TYPE,
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


async def _owned_job(db: DbSession, job_id: uuid.UUID, user: User) -> Job:
    job = (
        await db.execute(select(Job).where(Job.id == job_id, Job.user_id == user.id))
    ).scalar_one_or_none()
    if job is None:
        raise ApiError(404, "invalid_request", "No such job")
    return job


async def _status_payload(db: DbSession, job: Job) -> dict:
    return {
        "job_id": str(job.id),
        "status": job.status,
        "page_count": job.page_count,
        "pages_done": job.pages_done,
        "error": job.error,
        "created_at": job.created_at,
        "finished_at": job.finished_at,
        # What the parse cost, once settled (docs/billing.md § Routes).
        "credits": (await ledger.credits_by_job(db, [job.id])).get(job.id),
    }


async def _stored_result(db: DbSession, job_id: uuid.UUID) -> Result:
    result = (await db.execute(select(Result).where(Result.job_id == job_id))).scalar_one_or_none()
    if result is None:
        # From the session where the route loaded it to check its owner; read otherwise.
        job = await db.get(Job, job_id)
        if job is not None and job.status == "failed":
            # Final, not pending: "yet" would have an agent wait on a parse that is over.
            raise ApiError(
                404,
                "invalid_request",
                f"This parse failed ({job.error or 'no reason recorded'}) and has no result",
            )
        raise ApiError(404, "invalid_request", "This job has no result yet")
    return result


def _markdown_response(result: Result) -> PlainTextResponse:
    """The document as the web reader opens it: the reading copy of a checked parse."""
    payload = result_payload(result, reading_copy=True)
    return PlainTextResponse(payload["markdown"], media_type="text/markdown; charset=utf-8")


# The `last` aliases resolve an upload ticket to the job it created (docs/api.md). They
# are declared before the `{job_id}` routes so the literal path wins the match.


@router.get("/jobs/last")
async def last_job_status(job_id: TicketJobId, db: DbSession):
    return await _status_payload(db, await filing.job_of(db, job_id))


@router.get("/jobs/last/result")
async def last_job_result(job_id: TicketJobId, db: DbSession):
    return result_payload(await _stored_result(db, job_id), reading_copy=True)


@router.get("/jobs/last/result.md")
async def last_job_markdown(job_id: TicketJobId, db: DbSession):
    return _markdown_response(await _stored_result(db, job_id))


@router.get("/jobs/last/figures/{page}/{bbox}")
async def last_job_figure(
    page: int, bbox: str, job_id: TicketJobId, db: DbSession, settings: AppSettings
):
    return await library.figure_crop_response(settings, await filing.job_of(db, job_id), page, bbox)


@router.get("/jobs/{job_id}")
async def job_status(job_id: uuid.UUID, user: JobReader, db: DbSession):
    return await _status_payload(db, await _owned_job(db, job_id, user))


@router.get("/jobs/{job_id}/result")
async def job_result(job_id: uuid.UUID, user: JobReader, db: DbSession):
    await _owned_job(db, job_id, user)
    return result_payload(await _stored_result(db, job_id), reading_copy=True)


@router.get("/jobs/{job_id}/result.md")
async def job_markdown(job_id: uuid.UUID, user: JobReader, db: DbSession):
    await _owned_job(db, job_id, user)
    return _markdown_response(await _stored_result(db, job_id))


@router.get("/jobs/{job_id}/figures/{page}/{bbox}")
async def job_figure(
    job_id: uuid.UUID,
    page: int,
    bbox: str,
    user: JobReader,
    db: DbSession,
    settings: AppSettings,
):
    """One figure's crop, the one the web reader shows
    (docs/api.md § GET /v1/jobs/{id}/figures/{page}/{ymin},{xmin},{ymax},{xmax}): the job's
    own, never another parse's."""
    return await library.figure_crop_response(
        settings, await _owned_job(db, job_id, user), page, bbox
    )


@router.get("/jobs/{job_id}/events")
async def job_events(
    job_id: uuid.UUID, request: Request, user: JobReader, db: DbSession, settings: AppSettings
):
    """Progress stream; a terminal job replays its final event at once (docs/api.md)."""
    await _owned_job(db, job_id, user)
    return await _job_stream(request, db, settings, job_id)


# --- the library (docs/api.md § The library on the data plane) ----------------------------


def library_entry(row: Document, job: Job | None, path: str) -> dict:
    """One document as the data plane lists it: what a caller picks a document by, and
    `pages_done` for an app's progress bar, not the Files page's whole progress state."""
    kind = FILE_KIND if row.kind == FILE_KIND else (MARKDOWN_KIND if job is None else job.kind)
    return {
        "id": row.id,
        "folder_id": row.folder_id,
        "name": row.name,
        "path": path,
        "kind": kind,
        "status": None if job is None else job.status,
        "media_type": row.media_type if row.kind == FILE_KIND else None,
        "page_count": None if job is None else job.page_count,
        "pages_done": None if job is None else job.pages_done,
        "size_bytes": (
            row.size_bytes if row.kind == FILE_KIND else (None if job is None else job.size_bytes)
        ),
        "created_at": row.created_at,
        "finished_at": None if job is None else job.finished_at,
    }


async def library_index(db, user_id: int) -> dict:
    """The live library from one snapshot, without the Trash: `GET /v1/library`, and the
    rows the connector's `list_library` filters (docs/mcp.md § The library tools).

    One snapshot as `GET /api/library` takes it (`library.library_snapshot`), so no
    document is listed under a folder the same answer does not hold."""
    await library.library_snapshot(db)
    folders = await workspace_documents.user_folders(db, user_id)
    trashed = workspace_documents.trashed_folder_ids(folders.values())
    rows = (
        await db.execute(
            select(Document, Job)
            .outerjoin(Job, Job.id == Document.job_id)
            .where(Document.user_id == user_id, Document.trashed_at.is_(None))
            .options(*library.UNREAD_JOB_TEXT)
        )
    ).all()
    live_folders = [row for row in folders.values() if row.id not in trashed]
    documents = [
        library_entry(row, job, workspace_documents.item_path(folders, row.folder_id, row.name))
        for row, job in rows
        if row.folder_id not in trashed
    ]
    return {
        "folders": sorted(
            (
                {
                    "id": row.id,
                    "parent_id": row.parent_id,
                    "name": row.name,
                    "path": workspace_documents.item_path(folders, row.parent_id, row.name),
                }
                for row in live_folders
            ),
            key=lambda entry: entry["path"],
        ),
        "documents": sorted(documents, key=lambda entry: (entry["path"], entry["id"])),
    }


@router.get("/library")
async def read_library(user: LibraryUser, db: DbSession):
    return await library_index(db, user.id)


async def trash_index(db, user_id: int) -> list[dict]:
    """What the Trash holds, each item trashed on its own, newest first, by where Put Back
    returns it — `GET /v1/library/trash`, and the rows the connector's `list_library` lists
    with `trash` (docs/api.md § The library on the data plane). From one snapshot, as
    `library_index` reads."""
    await library.library_snapshot(db)
    entries = await organize.trash_entries(db, user_id)
    job_ids = [
        row.job_id for _, row in entries if isinstance(row, Document) and row.job_id is not None
    ]
    kinds = (
        dict((await db.execute(select(Job.id, Job.kind).where(Job.id.in_(job_ids)))).all())
        if job_ids
        else {}
    )

    def kind(row: Folder | Document) -> str:
        """`folder`, or a document's kind as `library_entry` gives it."""
        if isinstance(row, Folder):
            return "folder"
        if row.kind == FILE_KIND:
            return FILE_KIND
        if row.job_id is None:
            return MARKDOWN_KIND
        return kinds.get(row.job_id, row.kind)

    return [
        {
            "id": row.id,
            "kind": kind(row),
            "name": row.name,
            "path": path,
            "trashed_at": row.trashed_at,
        }
        for path, row in entries
    ]


@router.get("/library/trash")
async def read_trash(user: LibraryUser, db: DbSession):
    return {"trash": await trash_index(db, user.id)}


# --- organizing the library (docs/api.md § The library on the data plane) -----------------


class OrganizeNewFolder(BaseModel):
    path: str = Field(max_length=FOLDER_PATH_MAX)


class OrganizePaths(BaseModel):
    paths: list[str] = Field(min_length=1)


class OrganizeInto(OrganizePaths):
    to: str = Field(max_length=FOLDER_PATH_MAX)


class OrganizeRename(BaseModel):
    path: str
    name: str = Field(min_length=1, max_length=filing.DOCUMENT_NAME_MAX)


class OrganizeUndo(BaseModel):
    step: dict
    redo: bool = False


async def _organized(db: DbSession, settings, user_id: int, name: str, body: BaseModel) -> dict:
    """The connector's organizing tool `name` as a route: the body is its input, the answer
    its answer, under the locks a route takes around a Files operation — the backup lock
    shared, then the workspace lock. Nothing done and something refused is the first
    refusal's status, with every sentence as the message."""
    root = user_root(settings.workspaces_dir, user_id)
    # The wait for the lock can be long (a conversation's shell command holds it), and an
    # agent may send calls side by side: the session's connection, which the credential's
    # lookup opened and wrote nothing on, goes back to the pool while it waits.
    await db.rollback()
    async with backup_shared(root), workspace_lock(root):
        outcome = await organize.run(
            db,
            settings,
            user_id=user_id,
            author=git.API_AUTHOR,
            name=name,
            tool_input=body.model_dump(),
        )
    if outcome.is_error:
        assert outcome.refusal is not None
        raise ApiError(outcome.refusal.status_code, outcome.refusal.error_type, outcome.text)
    return {
        "result": outcome.text,
        "done": outcome.done,
        "failed": outcome.failed,
        "undo": outcome.undo,
    }


@router.post("/library/new_folder")
async def organize_new_folder(
    body: OrganizeNewFolder, user: LibraryUser, db: DbSession, settings: AppSettings
):
    return await _organized(db, settings, user.id, "new_folder", body)


@router.post("/library/move")
async def organize_move(
    body: OrganizeInto, user: LibraryUser, db: DbSession, settings: AppSettings
):
    return await _organized(db, settings, user.id, "move", body)


@router.post("/library/rename")
async def organize_rename(
    body: OrganizeRename, user: LibraryUser, db: DbSession, settings: AppSettings
):
    return await _organized(db, settings, user.id, "rename", body)


@router.post("/library/copy")
async def organize_copy(
    body: OrganizeInto, user: LibraryUser, db: DbSession, settings: AppSettings
):
    return await _organized(db, settings, user.id, "copy", body)


@router.post("/library/trash")
async def organize_trash(
    body: OrganizePaths, user: LibraryUser, db: DbSession, settings: AppSettings
):
    return await _organized(db, settings, user.id, "trash", body)


@router.post("/library/put_back")
async def organize_put_back(
    body: OrganizePaths, user: LibraryUser, db: DbSession, settings: AppSettings
):
    return await _organized(db, settings, user.id, "put_back", body)


@router.post("/library/undo")
async def organize_undo(
    body: OrganizeUndo, user: LibraryUser, db: DbSession, settings: AppSettings
):
    return await _organized(db, settings, user.id, "undo", body)


async def document_entry(db, settings, user_id: int, document_id: int) -> tuple[dict, Path | None]:
    """One live document of the caller's as the data plane lists it, plus whether its
    `…/original` answers: `GET /v1/library/documents/{id}`, and the `document` the
    connector's `read_document` and `write_document` answer with (docs/mcp.md § The
    library tools). Also returns what `…/original` answers with (`answering_original`),
    whose suffix names the file `read_document`'s `original` command lands."""
    row = await workspace_documents.owned_document(db, user_id, document_id)
    folders = await workspace_documents.user_folders(db, user_id)
    if not workspace_documents.is_live(row, folders):
        raise ApiError(404, "invalid_request", "No such document")
    job = await filing.job_of(db, row.job_id) if row.job_id is not None else None
    source = None
    if job is not None:
        root = user_root(settings.workspaces_dir, row.user_id)
        source = await workspace_documents.answering_original(db, root, row.id, job)
    entry = {
        **library_entry(row, job, workspace_documents.item_path(folders, row.folder_id, row.name)),
        "original": source is not None,
    }
    return entry, source


@router.get("/library/documents/{document_id}")
async def read_library_document(
    document_id: int, user: DocumentReader, db: DbSession, settings: AppSettings
):
    entry, _ = await document_entry(db, settings, user.id, document_id)
    return entry


def _text_response(text: str, revision: str) -> PlainTextResponse:
    return PlainTextResponse(
        text,
        media_type="text/markdown; charset=utf-8",
        headers={"ETag": f'"{revision}"', "Cache-Control": "private, no-store"},
    )


@router.get("/library/documents/{document_id}/doc.md")
async def read_document_text(
    document_id: int, user: DocumentReader, db: DbSession, settings: AppSettings
):
    content = await library.document_content(document_id, user, db, settings)
    return _text_response(content["markdown"], content["revision"])


@router.get("/library/documents/{document_id}/notes.md")
async def read_document_notes(
    document_id: int, user: DocumentReader, db: DbSession, settings: AppSettings
):
    content = await library.document_content(document_id, user, db, settings)
    return _text_response(content["notes"], content["notes_revision"])


async def _edited_text(request: Request, settings) -> tuple[str, str]:
    """What a save sends (docs/api.md § The library on the data plane): the revision its
    `If-Match` names — the ETag's opaque value, `W/` and quotes dropped; `*` names none,
    since a save must say which copy it was made from — and the body as raw UTF-8 under
    `CONTENT_MAX_BYTES`, refused as it arrives past the cap."""
    base = request.headers.get("if-match", "").strip().removeprefix("W/").strip('"').strip()
    if base in ("", "*"):
        raise ApiError(
            428,
            "invalid_request",
            "Send If-Match with the ETag of the copy you edited, so nothing is overwritten unseen",
        )
    body = bytearray()
    async for chunk in request.stream():
        body.extend(chunk)
        if len(body) > settings.content_max_bytes:
            raise ApiError(413, "invalid_request", "The content is too large to save")
    try:
        return body.decode("utf-8"), base
    except UnicodeDecodeError as exc:
        raise ApiError(400, "invalid_request", "The body is not UTF-8 text") from exc


@router.put("/library/documents/{document_id}/doc.md")
async def save_document_text(
    document_id: int,
    request: Request,
    user: DocumentWriter,
    db: DbSession,
    settings: AppSettings,
):
    # Authentication's transaction ends before the body (docs/api.md § Database connections).
    await db.commit()
    text, base = await _edited_text(request, settings)
    row = await workspace_documents.live_text_document(db, user.id, document_id)
    revision = await workspace_documents.write_content(
        db, settings, row, markdown=text, base_revision=base, author=git.API_AUTHOR
    )
    return JSONResponse({"revision": revision}, headers={"ETag": f'"{revision}"'})


@router.put("/library/documents/{document_id}/notes.md")
async def save_document_notes(
    document_id: int,
    request: Request,
    user: DocumentWriter,
    db: DbSession,
    settings: AppSettings,
):
    # Authentication's transaction ends before the body (docs/api.md § Database connections).
    await db.commit()
    text, base = await _edited_text(request, settings)
    row = await workspace_documents.live_text_document(db, user.id, document_id)
    revision = await workspace_documents.write_notes(
        db, settings, row, text=text, base_revision=base, author=git.API_AUTHOR
    )
    return JSONResponse({"revision": revision}, headers={"ETag": f'"{revision}"'})


@router.get("/library/documents/{document_id}/figures/{page}/{bbox}")
async def read_document_figure(
    document_id: int,
    page: int,
    bbox: str,
    user: DocumentReader,
    db: DbSession,
    settings: AppSettings,
):
    return await library.document_figure(document_id, page, bbox, user, db, settings)


@router.get("/library/documents/{document_id}/images/{name}")
async def read_document_image(
    document_id: int, name: str, user: DocumentReader, db: DbSession, settings: AppSettings
):
    return await library.document_image(document_id, name, user, db, settings)


@router.get("/library/documents/{document_id}/original")
async def read_document_original(
    document_id: int,
    request: Request,
    user: DocumentReader,
    db: DbSession,
    settings: AppSettings,
    download: bool = Query(default=False),
):
    return await library.document_original(document_id, request, user, db, settings, download)


@router.get("/library/documents/{document_id}/file")
async def read_document_file(
    document_id: int,
    request: Request,
    user: DocumentReader,
    db: DbSession,
    settings: AppSettings,
    download: bool = Query(default=False),
):
    return await library.document_file(document_id, request, user, db, settings, download)
