"""Control plane `/api/*` — session-cookie authenticated, consumed by the web app.

Mutations additionally require an `X-Requested-With` header (CSRF pairing with
SameSite=Lax), enforced by `require_csrf_header`.
"""

from __future__ import annotations

import asyncio
import html
import logging
import secrets
from datetime import timedelta
from pathlib import Path
from typing import Annotated

from authlib.integrations.starlette_client import OAuthError
from fastapi import APIRouter, Form, Query, Request, Response, status
from fastapi.responses import HTMLResponse, JSONResponse, RedirectResponse
from joserfc.errors import JoseError
from pydantic import BaseModel, Field
from sqlalchemy import delete, select
from sqlalchemy import update as sa_update
from sqlalchemy.ext.asyncio import AsyncSession

from ..admin.groups import join_owner_group, permissions_of
from ..agents import AGENTS, CHAT, CHECK, PARSE, AgentDefinition, get_agent
from ..agents import chat as chat_agent
from ..agents import memory as memory_defs
from ..agents import skills as skill_defs
from ..agents import subagents as subagent_defs
from ..agents.bbox import convention_for_model
from ..agents.summary import TITLE_MAX_CHARS
from ..auth.api_keys import create_api_key
from ..auth.apple import APPLE_NONCE_KEY, claims_bool, upsert_apple_user
from ..auth.apple import client_secret as apple_client_secret
from ..auth.apple import revoke as revoke_apple
from ..auth.deps import AppCaller, AppSettings, AppUser, CsrfGuard, DbSession, SessionUser
from ..auth.oidc import (
    DEV_LOGIN_FORM_KEY,
    DEV_USER_EMAIL,
    DEV_USER_SUB,
    POST_LOGIN_KEY,
    POST_LOGIN_LOCALE_KEY,
    upsert_user,
)
from ..auth.sessions import SESSION_COOKIE, SESSION_TTL, create_session, delete_session
from ..billing import ledger, pay
from ..billing.plans import ENDED_STATUSES
from ..config import Settings
from ..db.models import (
    DOCUMENT_VIEWS,
    EFFORT_DEFAULT,
    EFFORT_LEVELS,
    AgentSetting,
    ApiKey,
    ChatAttachment,
    ChatTurn,
    Checkout,
    Job,
    Skill,
    Subagent,
    Subscription,
    User,
    utcnow,
)
from ..db.session import commit_or_conflict
from ..errors import ApiError
from ..jobs import chat_memory, chat_runner
from ..jobs.intake import PDF_MEDIA_TYPE
from ..jobs.queue import count_active_turns, lock_queued_work
from ..jobs.sweeper import discard_account
from ..parsing.attachments import ATTACHMENT_EXTENSIONS
from ..parsing.images import ACCEPTED_IMAGE_TYPES
from ..sandbox.client import SandboxClient, SandboxUnavailable
from ..upstream.client import agent_models, offered_models
from ..workspace import accounts
from ..workspace.agents_file import agents_file_text
from ..workspace.documents import (
    IMAGE_MEDIA_TYPES,
    MARKDOWN_EXTENSIONS,
    MARKDOWN_MEDIA_TYPE,
)
from ..workspace.layout import FILES_DIR, user_root
from ..workspace.locks import workspace_lock
from ..workspace.memory_file import memory_file_text, write_memory_file
from ..workspace.trash import lock_user
from .billing import me_fields
from .chat import LANGUAGE_TAG, LANGUAGE_TAG_MAX_CHARS
from .library import parse_auto_convert

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api", tags=["control"])

# Registered by main.py only when APP_ENV=local and AUTH_DEV_MODE=true (docs/auth.md).
dev_router = APIRouter(prefix="/api", tags=["control"])


def set_session_cookie(response: Response, token: str, settings: Settings) -> None:
    """Cookie flags are fixed by docs/auth.md § 1: HttpOnly, Secure, SameSite=Lax. Secure
    is dropped only for the dev login on a plain-http origin (`Settings.cookie_secure`)."""
    response.set_cookie(
        SESSION_COOKIE,
        token,
        max_age=int(SESSION_TTL.total_seconds()),
        httponly=True,
        secure=settings.cookie_secure,
        samesite="lax",
        path="/",
    )


# --- authentication -------------------------------------------------------------------


@router.get("/auth/login")
async def login(request: Request, settings: AppSettings, locale: str = ""):
    if not settings.google_oidc_configured:
        raise ApiError(503, "internal", "Google sign-in is not configured on this deployment")
    # The web app's locale lives in its URL, so the Google round trip is the one leg that
    # drops it. Parked here rather than round-tripped through Google's `state`, which
    # authlib owns, and validated against an allowlist on the way out (docs/auth.md § 1).
    request.session[POST_LOGIN_LOCALE_KEY] = locale
    return await request.app.state.oauth.google.authorize_redirect(
        request, f"{settings.app_url}/api/auth/callback"
    )


@router.get("/auth/callback")
async def callback(request: Request, db: DbSession, settings: AppSettings):
    try:
        token = await request.app.state.oauth.google.authorize_access_token(request)
    except OAuthError as exc:
        raise ApiError(400, "auth", f"Google sign-in failed: {exc.error}") from exc

    claims = token.get("userinfo") or {}
    if not claims.get("sub") or not claims.get("email"):
        raise ApiError(400, "auth", "Google sign-in returned no usable identity")

    verified = claims.get("email_verified") is True
    user = await upsert_user(
        db, claims["sub"], claims["email"], claims.get("name"), claims.get("picture"), verified
    )
    return await _finish_sign_in(request, db, settings, user, verified=verified)


async def _finish_sign_in(
    request: Request, db: AsyncSession, settings: Settings, user: User, verified: bool
) -> RedirectResponse:
    """The end both providers' callbacks share (docs/auth.md § 1): the session, the owner
    join, and the way back."""
    session_token = await create_session(db, user)
    # An `OWNER_EMAILS` address joins the console's owner group, provided the provider
    # verified it, in the same commit as the session (docs/admin.md § Groups).
    await join_owner_group(
        db,
        settings,
        user,
        verified=verified,
        ip=request.client.host if request.client else None,
    )
    await db.commit()
    response = RedirectResponse(_after_sign_in(request, settings), status_code=302)
    set_session_cookie(response, session_token, settings)
    return response


def _after_sign_in(request: Request, settings: Settings) -> str:
    """A connector flow parks the authorize request that sent the user here; only a path on
    this origin is honoured, so a parked value can never become an open redirect. An
    ordinary web login goes back to the web app in the locale it was started from."""
    parked = request.session.pop(POST_LOGIN_KEY, "")
    locale = request.session.pop(POST_LOGIN_LOCALE_KEY, "")
    if parked.startswith("/oauth/authorize"):
        return parked
    return settings.web_url_for_locale(str(locale))


@router.get("/auth/apple/login")
async def apple_login(request: Request, settings: AppSettings, locale: str = ""):
    if not settings.apple_signin_configured:
        raise ApiError(503, "internal", "Sign in with Apple is not configured on this deployment")
    request.session[POST_LOGIN_LOCALE_KEY] = locale
    # Without the `openid` scope Authlib makes no nonce of its own: this one is kept beside
    # the state and checked against the ID token (docs/auth.md § Sign in with Apple).
    nonce = secrets.token_urlsafe(16)
    request.session[APPLE_NONCE_KEY] = nonce
    return await request.app.state.oauth.apple.authorize_redirect(
        request, f"{settings.app_url}/api/auth/apple/callback", nonce=nonce
    )


@router.post("/auth/apple/callback")
async def apple_callback_post(
    code: Annotated[str, Form()] = "",
    state: Annotated[str, Form()] = "",
    error: Annotated[str, Form()] = "",
) -> HTMLResponse:
    """Apple's cross-site POST carries no Lax cookie, so the state cannot be checked here.
    A page posts the answer on to `/api/auth/apple/finish`, a same-site request that the
    cookie rides along with, so the code never lands in a URL or a log (docs/auth.md § Sign
    in with Apple)."""
    fields = {"error": error} if error else {"code": code, "state": state}
    inputs = "".join(
        f"<input type='hidden' name='{name}' value='{html.escape(value, quote=True)}'>"
        for name, value in fields.items()
    )
    return HTMLResponse(
        "<!doctype html><html><head><meta charset='utf-8'>"
        "<meta name='viewport' content='width=device-width,initial-scale=1'>"
        "<meta name='referrer' content='no-referrer'><title>Signing in</title></head>"
        f"<body><form method='post' action='/api/auth/apple/finish'>{inputs}"
        "<noscript><button type='submit'>Continue</button></noscript></form>"
        "<script>document.forms[0].submit()</script></body></html>",
        headers={"Cache-Control": "no-store"},
    )


@router.post("/auth/apple/finish")
async def apple_finish(
    request: Request,
    db: DbSession,
    settings: AppSettings,
    error: Annotated[str, Form()] = "",
):
    if not settings.apple_signin_configured:
        raise ApiError(503, "internal", "Sign in with Apple is not configured on this deployment")
    if error:
        # The reader pressed Cancel: back where they started, nothing changed.
        request.session.pop(APPLE_NONCE_KEY, None)
        return RedirectResponse(_after_sign_in(request, settings), status_code=302)
    nonce = request.session.pop(APPLE_NONCE_KEY, "")
    if not nonce:
        raise ApiError(400, "auth", "Apple sign-in failed")
    apple = request.app.state.oauth.apple
    apple.client_secret = apple_client_secret(settings)
    try:
        token = await apple.authorize_access_token(request)
        claims = await apple.parse_id_token(token, nonce=nonce)
    except (OAuthError, JoseError) as exc:
        raise ApiError(400, "auth", "Apple sign-in failed") from exc
    if not claims.get("sub") or not claims.get("email"):
        raise ApiError(400, "auth", "Apple sign-in returned no usable identity")

    user = await upsert_apple_user(db, dict(claims), token.get("refresh_token"), settings)
    return await _finish_sign_in(
        request, db, settings, user, verified=claims_bool(claims, "email_verified")
    )


@router.post("/auth/logout", dependencies=[CsrfGuard], status_code=status.HTTP_204_NO_CONTENT)
async def logout(request: Request, db: DbSession) -> Response:
    token = request.cookies.get(SESSION_COOKIE)
    if token:
        await delete_session(db, token)
        await db.commit()
    response = Response(status_code=status.HTTP_204_NO_CONTENT)
    response.delete_cookie(SESSION_COOKIE, path="/")
    return response


async def _dev_session(request: Request, db: AsyncSession, settings: Settings) -> tuple[User, str]:
    """Sign the dev user in: both dev-login routes' one body. Its address counts as
    verified, so `OWNER_EMAILS=dev@localhost` makes it an owner (docs/auth.md § 1)."""
    user = await upsert_user(db, DEV_USER_SUB, DEV_USER_EMAIL, "Local Developer")
    session_token = await create_session(db, user)
    await join_owner_group(
        db,
        settings,
        user,
        verified=True,
        ip=request.client.host if request.client else None,
    )
    await db.commit()
    return user, session_token


@dev_router.post("/auth/dev-login", dependencies=[CsrfGuard])
async def dev_login(request: Request, db: DbSession, settings: AppSettings):
    """Local-only shortcut so the stack is demoable without Google credentials."""
    user, session_token = await _dev_session(request, db, settings)
    response = JSONResponse({"user": {"id": user.id, "email": user.email}})
    set_session_cookie(response, session_token, settings)
    return response


@dev_router.post("/auth/dev-login/form")
async def dev_login_form(
    request: Request,
    db: DbSession,
    settings: AppSettings,
    token: Annotated[str, Form()] = "",
):
    """The dev login for `/oauth/authorize`'s sign-in page, which can send no header: its
    one-time token pairs with the transient signed cookie against CSRF, as the consent
    form's does, and it returns to the parked authorize request alone (docs/auth.md § 1)."""
    expected = request.session.pop(DEV_LOGIN_FORM_KEY, None)
    parked = request.session.pop(POST_LOGIN_KEY, "")
    if not expected or not secrets.compare_digest(expected, token):
        raise ApiError(403, "auth", "Expired form: start the sign-in again")
    if not parked.startswith("/oauth/authorize"):
        raise ApiError(400, "invalid_request", "No sign-in to return to")
    _, session_token = await _dev_session(request, db, settings)
    response = RedirectResponse(parked, status_code=status.HTTP_303_SEE_OTHER)
    set_session_cookie(response, session_token, settings)
    return response


# --- account --------------------------------------------------------------------------


@router.get("/site")
async def site(settings: AppSettings):
    """What the public policy pages print (docs/web.md § Pages): the deployment's support
    address and operator name, `null` when `.env` leaves them empty. Public, no session."""
    return {
        "support_email": settings.support_email or None,
        "operator_name": settings.operator_name or None,
        # Whether the sign-in page offers Apple beside Google (docs/web.md).
        "apple_sign_in": settings.apple_signin_configured,
    }


@router.get("/me")
async def me(user: AppUser, db: DbSession, settings: AppSettings):
    return {
        "user": {
            "id": user.id,
            "email": user.email,
            "name": user.name,
            "picture": user.picture,
        },
        # The plan and the balance, so the shell shows them without a second request
        # (docs/billing.md § Routes).
        **await me_fields(db, settings, user.id),
        # The parse agent's switch, so the Files page applies to a PDF or an image the cap
        # the server will: a parse's while it converts them, a file's while it keeps them
        # (docs/web.md § Files).
        "auto_convert": await parse_auto_convert(db, user.id),
        # Which view a converted PDF or image opens on the first time it is read
        # (docs/web.md § Result viewer, *Original and Markdown*).
        "default_view": user.default_view,
        # Whether the account menu offers the operator console: it is on and the account
        # holds any of its permissions — no re-login window here (docs/admin.md § Signing
        # in).
        "console": settings.console_enabled and bool(await permissions_of(db, user.id)),
        # What the upload UI is allowed to send, from the server's own configuration —
        # a limit written twice is a limit that drifts (docs/api.md § Limits).
        "limits": {
            "upload_max_bytes": settings.upload_max_bytes,
            "accepted_media_types": [PDF_MEDIA_TYPE, *ACCEPTED_IMAGE_TYPES, MARKDOWN_MEDIA_TYPE],
            # The extensions intake falls back to when a browser reports a generic type
            # for a file it has no association for (docs/api.md § Limits).
            "accepted_extensions": [
                ".pdf",
                *sorted(set(ACCEPTED_IMAGE_TYPES.values())),
                *MARKDOWN_EXTENSIONS,
            ],
            # A markdown upload is not parsed: which files are one, and their cap — the one a
            # `doc.md` is read under (docs/workspace.md § Markdown documents).
            "markdown_media_types": [MARKDOWN_MEDIA_TYPE],
            "markdown_extensions": list(MARKDOWN_EXTENSIONS),
            "markdown_max_bytes": settings.content_max_bytes,
            "image_media_types": list(IMAGE_MEDIA_TYPES),
            "image_max_bytes": settings.document_image_max_bytes,
            # The prompt dialogs count against the same cap the writes enforce.
            "prompt_max_chars": settings.system_prompt_max_chars,
            # What the chat composer may attach (docs/chat.md § What a user message carries).
            "attachment_max_bytes": settings.chat_attachment_max_bytes,
            "attachments_per_message": settings.chat_attachments_per_message,
            "attachment_extensions": list(ATTACHMENT_EXTENSIONS),
            # The Agent page's instructions and memory editors, and the composer's sections
            # and selection (docs/chat.md § Instructions, § Memory, § What a user message
            # carries).
            "instructions_max_chars": settings.chat_instructions_max_chars,
            "memory_max_chars": settings.chat_memory_max_chars,
            "sections_per_message": settings.chat_sections_per_message,
            "section_heading_max_chars": settings.chat_section_heading_max_chars,
            "selection_max_chars": settings.chat_selection_max_chars,
            # A conversation's rename field (docs/chat.md § Conversations, turns, events).
            "conversation_title_max_chars": TITLE_MAX_CHARS,
            # When the idle pass may queue a compaction of an open conversation, for the
            # panel to read it again then (docs/web.md § The agent panel).
            "idle_compact_lead_seconds": settings.chat_idle_compact_lead_seconds,
            # How long the Trash keeps an item, which its tab states; 0 = never emptied by
            # itself (docs/workspace.md § The Trash).
            "trash_retention_days": settings.trash_retention_days,
            # The most a file of any other kind may be (docs/workspace.md § Files).
            "file_max_bytes": settings.file_max_bytes,
        },
    }


class PreferencesPut(BaseModel):
    default_view: str = Field(max_length=16)


@router.put("/me/preferences", dependencies=[CsrfGuard])
async def put_preferences(body: PreferencesPut, user: SessionUser, db: DbSession):
    """The reader's own preferences (docs/api.md): which view a converted PDF or image
    opens on the first time it is read (docs/web.md § Result viewer, *Original and
    Markdown*)."""
    if body.default_view not in DOCUMENT_VIEWS:
        raise ApiError(400, "invalid_request", "default_view is original or markdown")
    await db.execute(
        sa_update(User).where(User.id == user.id).values(default_view=body.default_view)
    )
    await db.commit()
    return {"default_view": body.default_view}


@router.delete("/account", dependencies=[CsrfGuard], status_code=status.HTTP_204_NO_CONTENT)
async def delete_account(
    request: Request, user: AppUser, db: DbSession, settings: AppSettings
) -> Response:
    """Delete the signed-in account and everything of it, at once and for good
    (docs/auth.md § Deleting the account): refused while a subscription still renews or
    while a parse or an answer runs; otherwise the rows go in one commit, the files after
    it, and the session cookie is cleared."""
    user_id = user.id
    # Kano Pay has no cancel endpoint and a later account is a new subject: a subscription
    # left renewing could never be cancelled from here again. Pay's own answer, so a
    # cancellation made a minute ago counts — asked before any lock is taken, so no row
    # waits on the network — and written back under the user's lock as the webhook writes
    # it; the stored row when Pay is not configured.
    canonical: pay.PaySubscription | None = None
    unreachable: Exception | None = None
    if settings.kano_pay_configured:
        try:
            canonical = await pay.PayClient(settings).subscription(str(user_id))
        except (pay.PayUnavailable, pay.PayRefused) as exc:
            unreachable = exc
    async with workspace_lock(user_root(settings.workspaces_dir, user_id)):
        await lock_user(db, user_id)

        if not settings.kano_pay_configured:
            subscription = await db.get(Subscription, user_id)
        elif unreachable is not None:
            held = await db.get(Subscription, user_id) or await db.get(Checkout, user_id)
            if held is not None:
                logger.warning(
                    "account %d: the subscription fetch failed: %s", user_id, unreachable
                )
                raise ApiError(
                    503, "pay_unavailable", "The payment service is unavailable; try again"
                ) from unreachable
            subscription = None
        else:
            if canonical is not None:
                await pay.apply_canonical(db, user_id, canonical)
            # The newer of Pay's answer and what a notification wrote while this request
            # waited for the locks: the write keeps whichever version is newer.
            subscription = await db.get(Subscription, user_id, populate_existing=True)
        if (
            subscription is not None
            and subscription.status not in ENDED_STATUSES
            and not subscription.cancel_at_period_end
        ):
            # What Pay answered stays written, as a refresh would have left it.
            await db.commit()
            raise ApiError(409, "subscription_active", "Cancel your subscription first")
        # A checkout still open can be paid after the account is gone, and Pay would start
        # a subscription for a subject no one can sign in as again: the account waits
        # until it can no longer be paid. Pay's answer above completes a paid one.
        checkout = await db.get(Checkout, user_id, populate_existing=True)
        if (
            settings.kano_pay_configured
            and checkout is not None
            and checkout.completed_at is None
            and checkout.created_at
            > utcnow() - timedelta(seconds=settings.kano_pay_checkout_lifetime_seconds)
        ):
            await db.commit()
            raise ApiError(409, "checkout_open", "A checkout you started can still be paid")

        # Queued work is locked, so no claim starts it, and goes with the account;
        # running work would go on writing files and usage as it goes.
        await lock_queued_work(db, user_id)
        running_job = await db.scalar(
            select(Job.id).where(Job.user_id == user_id, Job.status == "running").limit(1)
        )
        # Running, or cancelled and not yet wound down by the worker.
        running_turn = await db.scalar(
            select(ChatTurn.id)
            .where(
                ChatTurn.user_id == user_id,
                ChatTurn.finished_at.is_(None),
                ChatTurn.status != "queued",
            )
            .limit(1)
        )
        if running_job is not None or running_turn is not None:
            raise ApiError(
                409,
                "invalid_request",
                "A parse or an answer is still running; try again when it finishes",
            )

        # The VM's only storage is the directory removed below; a runner that cannot stop
        # it does not hold the deletion up.
        if settings.sandbox_configured:
            try:
                await SandboxClient(settings).stop(user_id)
            except SandboxUnavailable:
                logger.warning("account %d: the sandbox could not be stopped", user_id)

        job_ids = list((await db.execute(select(Job.id).where(Job.user_id == user_id))).scalars())
        attachment_ids = list(
            (
                await db.execute(select(ChatAttachment.id).where(ChatAttachment.user_id == user_id))
            ).scalars()
        )
        # What the worker's sweep needs to finish the files should this process die
        # after the commit.
        await asyncio.to_thread(accounts.write_marker, settings.workspaces_dir, user_id, job_ids)
        # Read before the row goes: Apple is told after the commit (docs/auth.md § Deleting
        # the account).
        apple_tokens = (
            await db.execute(
                select(User.apple_refresh_token, User.apple_app_refresh_token).where(
                    User.id == user_id
                )
            )
        ).one_or_none()
        await db.execute(delete(User).where(User.id == user_id))
        await db.commit()

        # The rows are gone: a file that will not go is logged, and the sweep finishes it.
        try:
            await discard_account(settings, user_id, job_ids, attachment_ids)
        except Exception:  # the account is deleted either way
            logger.exception("account %d: its files wait for the sweep", user_id)
        if apple_tokens and settings.apple_signin_configured:
            web_token, app_token = apple_tokens
            if web_token:
                await revoke_apple(settings, user_id, web_token)
            if app_token:
                await revoke_apple(settings, user_id, app_token, settings.apple_bundle_id)

    request.app.state.pay_refreshed.pop(user_id, None)
    response = Response(status_code=status.HTTP_204_NO_CONTENT)
    response.delete_cookie(SESSION_COOKIE, path="/")
    return response


# --- API keys -------------------------------------------------------------------------


class ApiKeyCreate(BaseModel):
    name: str = Field(min_length=1, max_length=255)


@router.get("/keys")
async def list_keys(user: SessionUser, db: DbSession):
    rows = (
        (
            await db.execute(
                select(ApiKey)
                .where(ApiKey.user_id == user.id, ApiKey.revoked_at.is_(None))
                .order_by(ApiKey.created_at.desc())
            )
        )
        .scalars()
        .all()
    )
    return {
        "keys": [
            {
                "id": row.id,
                "name": row.name,
                "prefix": row.prefix,
                "created_at": row.created_at,
                "last_used_at": row.last_used_at,
            }
            for row in rows
        ]
    }


@router.post("/keys", dependencies=[CsrfGuard], status_code=status.HTTP_201_CREATED)
async def create_key(body: ApiKeyCreate, user: SessionUser, db: DbSession):
    row, plaintext = await create_api_key(db, user, body.name)
    await db.commit()
    # `key` is returned exactly once and never stored in plaintext (docs/auth.md).
    return {
        "id": row.id,
        "name": row.name,
        "prefix": row.prefix,
        "created_at": row.created_at,
        "key": plaintext,
    }


@router.delete("/keys/{key_id}", dependencies=[CsrfGuard], status_code=status.HTTP_204_NO_CONTENT)
async def revoke_key(key_id: int, user: SessionUser, db: DbSession) -> Response:
    row = (
        await db.execute(select(ApiKey).where(ApiKey.id == key_id, ApiKey.user_id == user.id))
    ).scalar_one_or_none()
    if row is None or row.revoked_at is not None:
        raise ApiError(404, "invalid_request", "No such API key")
    row.revoked_at = utcnow()
    await db.commit()
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# --- agents ---------------------------------------------------------------------------


def _known_agent(name: str) -> AgentDefinition:
    agent = get_agent(name)
    if agent is None:
        raise ApiError(404, "invalid_request", f"No such agent '{name}'")
    return agent


def _effective_model(settings: AppSettings, agent: str, row: AgentSetting | None) -> str | None:
    """The model the agent runs, as `GET /api/agents` answers it (docs/api.md): the
    deployment's for parse and check, the reader's pick for chat — null for the default,
    the first of a list only the live catalog can say."""
    if agent == CHAT.name:
        return row.model if row else None
    models = offered_models(settings, agent)
    return models[0] if models else None


def _agent_settings_payload(settings: AppSettings, agent: str, row: AgentSetting | None) -> dict:
    return {
        "model": _effective_model(settings, agent, row),
        # The user's own template; null for the agent's default (docs/agents.md).
        "prompt": row.prompt if row else None,
        "effort": row.effort if row else EFFORT_DEFAULT,
        # The chat agent's own: instructions appended after the prompt, the languages it
        # answers and translates into, and the memory switches (docs/agents.md).
        "instructions": row.instructions if row else None,
        "answer_language": row.answer_language if row else None,
        "translate_language": row.translate_language if row else None,
        "memory_auto": row.memory_auto if row else True,
        "memory_paused": row.memory_paused if row else False,
        # And whether the worker compacts the reader's long conversations before their
        # cache expires (docs/chat.md § Compaction).
        "idle_compact": row.idle_compact if row else True,
        # The parse agent's own: the model a blocked page goes to — the deployment's, a
        # fact — and whether it goes there on its own (docs/parsing.md § Fallback model).
        "fallback_model": (settings.parse_fallback_model or None) if agent == PARSE.name else None,
        "auto_fallback": row.auto_fallback if row else False,
        # And whether a PDF or an image uploaded on the Files page is converted on arrival:
        # off unless the reader turned it on (docs/workspace.md § Files).
        "auto_convert": row.auto_convert if row else False,
        # The check agent's own: whether a Files upload is checked before it opens
        # (docs/parsing.md § Format check).
        "auto_check": row.auto_check if row else True,
    }


def _bbox_payload(settings: AppSettings, agent: str, row: AgentSetting | None) -> dict:
    convention = convention_for_model(_effective_model(settings, agent, row))
    return {"family": convention.family, "format": convention.format}


def _agent_tools(name: str, shell: bool, settings: AppSettings) -> list[str]:
    if name != CHAT.name:
        return []
    return [str(tool["name"]) for tool in chat_runner.turn_tools(shell, settings)]


@router.get("/agents")
async def list_agents(user: AppUser, db: DbSession, settings: AppSettings):
    """The registry with the caller's settings for each agent (docs/agents.md)."""
    rows = {
        row.agent: row
        for row in (
            await db.execute(select(AgentSetting).where(AgentSetting.user_id == user.id))
        ).scalars()
    }
    shell = ledger.sandbox_granted(settings, await ledger.plan_of(db, settings, user.id))
    return {
        "agents": [
            {
                "name": agent.name,
                "input": agent.input,
                "output": agent.output,
                # What the prompt dialog opens on when the user saved no prompt, and the
                # tokens it offers as chips (docs/web.md).
                "default_prompt": agent.default_prompt_template,
                "prompt_tokens": list(agent.prompt_tokens),
                # The tools this deployment really gives this user's agent: `bash` only
                # on a plan that grants it, with a sandbox runner configured
                # (docs/chat.md § Tools, docs/billing.md § Plans).
                "tools": _agent_tools(agent.name, shell, settings),
                "settings": _agent_settings_payload(settings, agent.name, rows.get(agent.name)),
                # A fact about the model, not a setting: the coordinate convention the
                # pipeline will ask it for (docs/parsing.md § Coordinate conventions).
                "bbox": _bbox_payload(settings, agent.name, rows.get(agent.name)),
            }
            for agent in AGENTS.values()
        ]
    }


class AgentSettingsPut(BaseModel):
    """Partial update: only the fields present in the body change (docs/api.md)."""

    # The chat agent's own: one of the offered models, null their first (docs/api.md).
    model: str | None = Field(default=None, max_length=255)
    # Capped in the route, where the settings are (`SYSTEM_PROMPT_MAX_CHARS`).
    prompt: str | None = None
    effort: str | None = Field(default=None, max_length=8)
    # The chat agent's own, the instructions the check agent's too (docs/agents.md);
    # checked in the route, which answers 400 for each — capped where the settings are
    # (`CHAT_INSTRUCTIONS_MAX_CHARS`).
    instructions: str | None = None
    answer_language: str | None = None
    translate_language: str | None = None
    memory_auto: bool | None = None
    memory_paused: bool | None = None
    idle_compact: bool | None = None
    # The parse agent's own (docs/agents.md).
    auto_fallback: bool | None = None
    auto_convert: bool | None = None
    # The check agent's own (docs/agents.md).
    auto_check: bool | None = None


# The settings only some agents take, and which (docs/agents.md § Per-agent settings).
SETTING_OWNERS: dict[str, tuple[str, ...]] = {
    "model": (CHAT.name,),
    "instructions": (CHAT.name, CHECK.name),
    "answer_language": (CHAT.name,),
    "translate_language": (CHAT.name,),
    "memory_auto": (CHAT.name,),
    "memory_paused": (CHAT.name,),
    "idle_compact": (CHAT.name,),
    "auto_fallback": (PARSE.name,),
    "auto_convert": (PARSE.name,),
    "auto_check": (CHECK.name,),
}


def _checked_language(value: str | None, label: str) -> str | None:
    """A language tag, or None to follow the reader's locale; 400 for anything else."""
    tag = (value or "").strip()
    if not tag:
        return None
    if len(tag) > LANGUAGE_TAG_MAX_CHARS or not LANGUAGE_TAG.fullmatch(tag):
        raise ApiError(400, "invalid_request", f"{label} must be a language tag such as zh-TW")
    return tag


def _checked_instructions(value: str | None, settings: AppSettings) -> str | None:
    """The reader's instructions cleaned of what pasted text carries unseen, trimmed and
    capped in characters as cleaned; empty is none (docs/chat.md § Instructions)."""
    instructions = memory_defs.clean_text(value or "", single_line=False) or None
    if instructions is not None and len(instructions) > settings.chat_instructions_max_chars:
        raise ApiError(
            400,
            "invalid_request",
            f"The instructions exceed {settings.chat_instructions_max_chars} characters",
        )
    return instructions


@router.put("/agents/{agent_name}/settings", dependencies=[CsrfGuard])
async def put_agent_settings(
    agent_name: str, body: AgentSettingsPut, caller: AppCaller, db: DbSession, settings: AppSettings
):
    user, by_app = caller
    agent = _known_agent(agent_name)
    provided = body.model_fields_set
    # The app's token changes the chat agent's effort and nothing else (docs/api.md § The
    # app's bearer).
    if by_app and (agent.name != CHAT.name or provided != {"effort"} or body.effort is None):
        raise ApiError(403, "auth", "The app changes only the chat agent's effort")
    foreign = [
        name
        for name, owners in SETTING_OWNERS.items()
        if name in provided and agent.name not in owners
    ]
    if foreign:
        raise ApiError(
            400, "invalid_request", f"The {agent.name} agent takes no {', '.join(foreign)}"
        )
    for switch in (
        "memory_auto",
        "memory_paused",
        "idle_compact",
        "auto_fallback",
        "auto_convert",
        "auto_check",
    ):
        if switch in provided and getattr(body, switch) is None:
            raise ApiError(400, "invalid_request", f"{switch} is true or false")
    instructions = (
        _checked_instructions(body.instructions, settings) if "instructions" in provided else None
    )
    answer_language = _checked_language(body.answer_language, "answer_language")
    translate_language = _checked_language(body.translate_language, "translate_language")
    prompt: str | None = None
    if "prompt" in provided:
        prompt = (body.prompt or "").strip() or None
        # The default stored as no prompt, so a later default reaches it — before the cap,
        # which is the reader's own prompt's, not the default's.
        if prompt == agent.default_prompt_template.strip():
            prompt = None
        if prompt is not None and len(prompt) > settings.system_prompt_max_chars:
            raise ApiError(
                400,
                "invalid_request",
                f"The prompt exceeds {settings.system_prompt_max_chars} characters",
            )
    model: str | None = None
    if "model" in provided:
        model = (body.model or "").strip() or None
        if model is not None and model not in {
            entry["id"] for entry in await agent_models(settings, CHAT.name)
        }:
            # The offered list, read live (docs/billing.md § Models).
            raise ApiError(400, "invalid_request", "That model is not one the chat agent offers")
        if model is not None and not ledger.runs_chat_model(
            settings, await ledger.plan_of(db, settings, user.id), model
        ):
            raise ApiError(400, "invalid_request", "That model is not on your plan")
    if body.effort is not None and body.effort not in EFFORT_LEVELS:
        raise ApiError(400, "invalid_request", "effort must be one of " + ", ".join(EFFORT_LEVELS))

    if "memory_paused" in provided:
        # The reader's row, held until the commit: the `memory` tool reads the switch under
        # it, so a Pause waits for a call already deciding and every later call sees it
        # (docs/chat.md § Memory).
        await lock_user(db, user.id)
    row = (
        await db.execute(
            select(AgentSetting).where(
                AgentSetting.user_id == user.id, AgentSetting.agent == agent.name
            )
        )
    ).scalar_one_or_none()
    if row is None:
        row = AgentSetting(user_id=user.id, agent=agent.name)
        db.add(row)
    if "model" in provided:
        row.model = model
    if "auto_fallback" in provided:
        row.auto_fallback = bool(body.auto_fallback)
    if "auto_convert" in provided:
        row.auto_convert = bool(body.auto_convert)
    if "auto_check" in provided:
        row.auto_check = bool(body.auto_check)
    if "prompt" in provided:
        row.prompt = prompt
    if "effort" in provided:
        row.effort = body.effort or EFFORT_DEFAULT
    if "instructions" in provided:
        row.instructions = instructions
    if "answer_language" in provided:
        row.answer_language = answer_language
    if "translate_language" in provided:
        row.translate_language = translate_language
    if "memory_auto" in provided:
        row.memory_auto = bool(body.memory_auto)
    if "memory_paused" in provided:
        row.memory_paused = bool(body.memory_paused)
    if "idle_compact" in provided:
        row.idle_compact = bool(body.idle_compact)
    # Another request created this agent's row between the lookup and this commit — two
    # first saves racing, not a 500.
    await commit_or_conflict(db, "The settings were saved elsewhere at the same time")
    # The convention follows the model, so a write answers the new one along with the row.
    return {
        **_agent_settings_payload(settings, agent.name, row),
        "bbox": _bbox_payload(settings, agent.name, row),
    }


@router.get("/agents/chat/context")
async def chat_agent_context(
    user: SessionUser,
    db: DbSession,
    settings: AppSettings,
    locale: str = Query(
        default="en", max_length=LANGUAGE_TAG_MAX_CHARS, pattern=LANGUAGE_TAG.pattern
    ),
):
    """What the chat agent receives, rendered by the code the runner uses, for the Agent
    page's drawer (docs/api.md): the system blocks in the order a turn sends them and the
    turn block a message sent now in `locale` would carry. No document is open on the Agent
    page, so the prompt keeps its tokens. Reads only: nothing is materialized and no
    snapshot is taken."""
    setting = (
        await db.execute(
            select(AgentSetting).where(
                AgentSetting.user_id == user.id, AgentSetting.agent == CHAT.name
            )
        )
    ).scalar_one_or_none()
    own_prompt = setting.prompt if setting and setting.prompt else None
    skills = skill_defs.resolve_skills(
        (await db.execute(select(Skill).where(Skill.user_id == user.id))).scalars()
    )
    subagents = subagent_defs.resolve_subagents(
        (await db.execute(select(Subagent).where(Subagent.user_id == user.id))).scalars()
    )
    # What a new conversation would load: the first turn's selection over every
    # document's memories (docs/chat.md § Memory).
    auto = setting.memory_auto if setting else True
    paused = setting.memory_paused if setting else False
    loaded = (
        []
        if paused
        else chat_memory.first_turn_selection(
            await chat_memory.applicable_memories(db, user.id, None),
            settings,
        )
    )
    shell = ledger.sandbox_granted(settings, await ledger.plan_of(db, settings, user.id))
    tools = _agent_tools(CHAT.name, shell, settings)
    parts = chat_agent.system_parts(
        # Without a document the template keeps its tokens, its tool lines filtered as a
        # turn's would be.
        chat_agent.render_system_prompt(
            own_prompt or CHAT.default_prompt_template, None, tools=tools
        ),
        instructions=setting.instructions if setting else None,
        catalogue=chat_runner.turn_catalogue(skills, subagents),
        memory=memory_defs.render_memory_block(loaded, auto=auto, paused=paused),
        # The memory file as a new conversation would read it (docs/chat.md § Memory).
        memory_file=chat_agent.render_memory_file(
            await memory_file_text(settings, user.id), settings.chat_memory_file_max_chars
        ),
        # The AGENTS.md a new conversation reads with no document named: the root file
        # alone (docs/chat.md § AGENTS.md).
        agents_file=chat_agent.render_agents_file(
            await agents_file_text(settings, user.id, Path(FILES_DIR)),
            settings.chat_agents_file_max_chars,
        ),
    )
    extras = {
        "prompt": {"own": own_prompt is not None},
        "catalogue": {"skills": sum(1 for skill in skills if skill.model_invocable)},
        "memory": {"count": len(loaded), "paused": paused},
    }
    turn = chat_agent.turn_note(
        "<revision>",
        locale,
        setting.answer_language if setting else None,
        setting.translate_language if setting else None,
    )
    return {
        "parts": [
            {
                "kind": part.kind,
                "text": part.text,
                "chars": len(part.text),
                **extras.get(part.kind, {}),
            }
            for part in parts
        ],
        "turn": {"text": turn, "chars": len(turn)},
    }


@router.get("/agents/chat/memory-file")
async def read_memory_file(user: SessionUser, settings: AppSettings):
    """The chat agent's memory file as it is now, and how much of it a turn reads
    (docs/chat.md § Memory, *The memory file*)."""
    return {
        "text": await memory_file_text(settings, user.id),
        "max_chars": settings.chat_memory_file_max_chars,
    }


class MemoryFilePut(BaseModel):
    text: str


@router.put("/agents/chat/memory-file", dependencies=[CsrfGuard])
async def put_memory_file(
    body: MemoryFilePut, user: SessionUser, db: DbSession, settings: AppSettings
):
    """The reader's own text, written as a revision of theirs under the workspace lock —
    taken first, then the user's row, the order every workspace mutation takes — and
    refused while any turn of the reader is unfinished, since a turn may be writing it
    (docs/chat.md § Memory, *The memory file*)."""
    text = memory_defs.clean_text(body.text, single_line=False)
    if len(text) > settings.chat_memory_file_max_chars:
        raise ApiError(
            400,
            "invalid_request",
            f"The memory file exceeds {settings.chat_memory_file_max_chars} characters",
        )
    stored = f"{text}\n" if text else ""
    root = user_root(settings.workspaces_dir, user.id)
    async with workspace_lock(root):
        # The send's lock: no turn is queued under the decision below.
        await lock_user(db, user.id)
        if await count_active_turns(db, user.id):
            raise ApiError(
                409,
                "invalid_request",
                "A conversation is still answering; wait for it to finish before saving",
            )
        await asyncio.to_thread(write_memory_file, root, stored, settings.content_max_bytes)
        await db.commit()
    return {"text": stored}


@router.get("/agents/{agent_name}/models")
async def list_agent_models(agent_name: str, user: AppUser, db: DbSession, settings: AppSettings):
    """The models the agent may run — the Agent page's model picker — and, for the chat
    agent, the one the caller's conversations start on when they picked none (docs/api.md)."""
    agent = _known_agent(agent_name)
    models = await agent_models(settings, agent.name)
    if agent.name != CHAT.name:
        return {"data": models}
    plan = await ledger.plan_of(db, settings, user.id)
    allowed, default = ledger.plan_chat_models(settings, plan, [entry["id"] for entry in models])
    return {"data": [entry for entry in models if entry["id"] in allowed], "default": default}
