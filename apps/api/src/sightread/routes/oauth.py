"""OAuth 2.1 authorization server endpoints (docs/auth.md § 4).

Two audiences, two error shapes: `/.well-known/*`, `/oauth/register` and `/oauth/token` are
read by OAuth clients and answer in RFC form (`{"error": "...", "error_description": "..."}`),
while `/oauth/authorize` is read by a human in a browser and answers in HTML. The app's own
error envelope stays on `/v1` and `/api`, where its clients live.

The consent page is served from here on purpose: the browser lands on the API origin
holding the session cookie, and a redirect through the Nuxt app would only add a hop that
can lose the request (docs/auth.md).
"""

from __future__ import annotations

import html
import secrets
from typing import Annotated
from urllib.parse import urlencode

from fastapi import APIRouter, Form, Request
from fastapi.responses import HTMLResponse, JSONResponse, RedirectResponse

from ..admin.groups import join_owner_group
from ..auth.apple import APPLE_ISSUER, claims_bool, upsert_apple_user
from ..auth.deps import AppSettings, DbSession
from ..auth.native import (
    APPLE_KEYS_URL,
    GOOGLE_ISSUERS,
    GOOGLE_KEYS_URL,
    NativeSignInError,
    redeem_apple_code,
    verify_id_token,
)
from ..auth.oauth_as import (
    APP_GRANTED_SCOPE,
    CODE_CHALLENGE_METHOD,
    GRANTED_SCOPE,
    LIBRARY_SCOPE,
    ORGANIZE_SCOPE,
    SCOPE,
    IssuedTokens,
    RegistrationError,
    exchange_code,
    get_client,
    issue_code,
    issue_tokens,
    refresh_tokens,
    register_client,
    revoke_client_grants,
    valid_redirect_uri,
)
from ..auth.oidc import DEV_LOGIN_FORM_KEY, POST_LOGIN_KEY, upsert_user
from ..auth.sessions import SESSION_COOKIE, resolve_session
from ..config import Settings
from ..db.models import OAuthClient, User
from ..mcp.server import MCP_PATH

router = APIRouter(tags=["oauth"])

# The Starlette session cookie also carries the consent CSRF token and, while a sign-in is
# in flight, the authorize request to come back to.
CONSENT_STATE_KEY = "oauth_consent"

NO_STORE = {"Cache-Control": "no-store", "Pragma": "no-cache"}

# The iOS app's native sign-in (docs/auth.md § 4, Native sign-in): RFC 8693 token exchange
# of a provider's ID token.
TOKEN_EXCHANGE = "urn:ietf:params:oauth:grant-type:token-exchange"  # noqa: S105
ID_TOKEN_TYPE = "urn:ietf:params:oauth:token-type:id_token"  # noqa: S105


def _oauth_error(status_code: int, error: str, description: str) -> JSONResponse:
    """RFC 6749 § 5.2 / RFC 7591 § 3.2.2 error body — what an OAuth client knows how to read."""
    return JSONResponse(
        status_code=status_code,
        content={"error": error, "error_description": description},
        headers=NO_STORE,
    )


# The product mark, inlined rather than linked: this page is the one surface a user meets
# before they trust us with an account, and a mark that arrives one request later (or not at
# all, behind a strict connector CSP) is worse than no mark. A copy of
# apps/web/public/favicon.svg; replace it with that file whenever the icons change.
MARK = (
    "<svg class='mark' viewBox='0 0 64 64' width='32' height='32' aria-hidden='true'>"
    "<rect width='64' height='64' rx='14' fill='#1d3461'/>"
    "<g transform='translate(32 32) scale(1.0) translate(-33.85 -31.55)'>"
    "<g transform='rotate(-6 32 32)'>"
    "<rect x='15' y='7' width='34' height='50' rx='3' fill='#fbf7ef'/>"
    "<path d='M21 16h14M21 22h9' stroke='#c9c2b4' stroke-width='2.6' stroke-linecap='round'/>"
    "</g><g transform='translate(43 30) rotate(20)'>"
    "<path d='M0 -26C8 -22 11 -13 10.5 -7L5.5 -5.4L9.6 -3C8.6 2 5.2 7.6 1.4 11L0 12L-1.4 11"
    "C-5 7 -7.2 2.4 -7.4 -2L-4.6 -3.6L-7.8 -5.6C-8 -14 -4.6 -22 0 -26Z' fill='#ffffff'"
    " stroke='#1d3461' stroke-width='1.6' stroke-linejoin='round'/>"
    "<path d='M0 -21V11.5' stroke='#1d3461' stroke-width='1.6' stroke-linecap='round'/>"
    "<path d='M0 12V23' stroke='#1d3461' stroke-width='2.8' stroke-linecap='round'/></g>"
    "<g transform='translate(20 48) rotate(-12) scale(0.95)'><g fill='#f5a3b7'>"
    "<path d='M0 -1C-4.5 -3 -5.6 -8 -3 -10.2C-2 -10.8 -0.8 -10.2 0 -9"
    "C0.8 -10.2 2 -10.8 3 -10.2C5.6 -8 4.5 -3 0 -1Z' transform='rotate(0)'/>"
    "<path d='M0 -1C-4.5 -3 -5.6 -8 -3 -10.2C-2 -10.8 -0.8 -10.2 0 -9"
    "C0.8 -10.2 2 -10.8 3 -10.2C5.6 -8 4.5 -3 0 -1Z' transform='rotate(72)'/>"
    "<path d='M0 -1C-4.5 -3 -5.6 -8 -3 -10.2C-2 -10.8 -0.8 -10.2 0 -9"
    "C0.8 -10.2 2 -10.8 3 -10.2C5.6 -8 4.5 -3 0 -1Z' transform='rotate(144)'/>"
    "<path d='M0 -1C-4.5 -3 -5.6 -8 -3 -10.2C-2 -10.8 -0.8 -10.2 0 -9"
    "C0.8 -10.2 2 -10.8 3 -10.2C5.6 -8 4.5 -3 0 -1Z' transform='rotate(216)'/>"
    "<path d='M0 -1C-4.5 -3 -5.6 -8 -3 -10.2C-2 -10.8 -0.8 -10.2 0 -9"
    "C0.8 -10.2 2 -10.8 3 -10.2C5.6 -8 4.5 -3 0 -1Z' transform='rotate(288)'/>"
    "</g><circle r='1.7' fill='#d9577a'/></g></g></svg>"
)

# The web app's tokens (apps/web/app/assets/css/main.css), narrowed to what one card needs.
# Duplicated on purpose: FastAPI renders this page, so it cannot import the Nuxt stylesheet,
# and pulling one in over the network would make consent depend on the web app being up.
# The face is the system's own, so nothing here waits on a font request a connector
# webview's CSP may refuse.
PAGE_STYLE = """
:root{color-scheme:light dark;
--bg:#f5f5f7;--surface:#ffffff;--sunken:#f5f5f7;--text:#1d1d1f;--muted:#6e6e73;
--accent:#0071e3;--accent-fg:#ffffff;--accent-hover:#0077ed;
--fill:rgb(118 118 128 / 12%);--fill-strong:rgb(118 118 128 / 20%);
--edge:rgb(0 0 0 / 8%);--shadow:rgb(0 0 0 / 10%)}
@media(prefers-color-scheme:dark){:root{
--bg:#000000;--surface:#1c1c1e;--sunken:#2c2c2e;--text:#f5f5f7;--muted:#98989d;
--accent:#0a84ff;--accent-hover:#409cff;
--fill:rgb(118 118 128 / 24%);--fill-strong:rgb(118 118 128 / 34%);
--edge:rgb(255 255 255 / 10%);--shadow:rgb(0 0 0 / 45%)}}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:grid;place-items:center;padding:24px;
background:var(--bg);color:var(--text);
font:400 15px/1.5 -apple-system,BlinkMacSystemFont,system-ui,"Segoe UI",Roboto,
"Helvetica Neue","PingFang TC","Noto Sans TC",sans-serif;
-webkit-font-smoothing:antialiased}
.card{width:100%;max-width:26rem;padding:28px;border-radius:20px;background:var(--surface);
box-shadow:0 0 0 .5px var(--edge),0 14px 40px var(--shadow)}
.head{display:flex;align-items:center;gap:12px;margin-bottom:16px}
.mark{flex:none}
h1{margin:0;font-size:20px;font-weight:600;letter-spacing:-0.01em}
p{margin:0 0 12px}
strong{font-weight:600}
.note{color:var(--muted);font-size:13px}
code{font:12px/1.5 ui-monospace,SFMono-Regular,"SF Mono",Menlo,Consolas,monospace;
background:var(--fill);border-radius:4px;padding:1px 5px}
/* The billing line is the one fact a user can be surprised by later, so it is set apart
   from the sentence above it rather than buried at the end of it. */
.terms{margin:16px 0 0;padding:12px 14px;border-radius:14px;background:var(--sunken);
color:var(--muted);font-size:13px}
.actions{display:flex;gap:8px;margin-top:24px}
button{flex:1;height:36px;padding:0 16px;border:0;border-radius:999px;cursor:pointer;
font:500 14px/1 inherit;font-family:inherit;
transition:background-color 120ms cubic-bezier(.33,0,.2,1)}
@media(pointer:coarse){button{height:44px}}
button:focus-visible{outline:3px solid color-mix(in srgb,var(--accent) 45%,transparent);
outline-offset:1px}
.approve{background:var(--accent);color:var(--accent-fg)}
.approve:hover{background:var(--accent-hover)}
.deny{background:var(--fill);color:var(--text)}
.deny:hover{background:var(--fill-strong)}
/* The two sign-in buttons: Apple's black on light and white on dark, Google's white with
   its grey border, the same size (docs/auth.md § 4, Signing in first). */
.signin{display:flex;flex-direction:column;gap:10px;margin-top:24px}
.signin a{display:flex;align-items:center;justify-content:center;gap:8px;height:44px;
border-radius:999px;font:500 15px/1 inherit;font-family:inherit;text-decoration:none}
.signin svg{width:18px;height:18px}
.apple{background:#000;color:#fff}
.google{background:#fff;color:#1f1f1f;border:1px solid #dadce0}
@media(prefers-color-scheme:dark){.apple{background:#fff;color:#000}
.google{background:#131314;color:#e3e3e3;border-color:#8e918f}}
"""

# Apple's mark and Google's "G", drawn inline: the page loads nothing from outside.
APPLE_MARK = (
    "<svg viewBox='0 0 24 24' aria-hidden='true'><path fill='currentColor' d='M12.152 6.896c"
    "-.948 0-2.415-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 "
    "1.519 12.09 1.013 1.454 2.208 3.09 3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 "
    "2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 1.156-1.688 1.636-3.325 1.662-3.415"
    "-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559-1.429-2.09-3.623"
    "-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245"
    "-3.83-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715"
    "-.688 3.559-1.701'/></svg>"
)
GOOGLE_MARK = (
    "<svg viewBox='0 0 18 18' aria-hidden='true'>"
    "<path fill='#4285F4' d='M17.64 9.2045c0-.6381-.0573-1.2518-.1636-1.8409H9v3.4814h4.8436"
    "c-.2086 1.125-.8427 2.0782-1.7959 2.7164v2.2581h2.9087c1.7018-1.5668 2.6836-3.874 "
    "2.6836-6.615z'/>"
    "<path fill='#34A853' d='M9 18c2.43 0 4.4673-.806 5.9564-2.1805l-2.9087-2.2581c-.8059.54"
    "-1.8368.859-3.0477.859-2.344 0-4.3282-1.5831-5.036-3.7104H.9574v2.3318C2.4382 15.9832 "
    "5.4818 18 9 18z'/>"
    "<path fill='#FBBC05' d='M3.964 10.71c-.18-.54-.2822-1.1168-.2822-1.71s.1023-1.17.2823"
    "-1.71V4.9582H.9573A8.9965 8.9965 0 0 0 0 9c0 1.4523.3477 2.8268.9573 4.0418L3.964 "
    "10.71z'/>"
    "<path fill='#EA4335' d='M9 3.5795c1.3214 0 2.5077.4541 3.4405 1.346l2.5813-2.5814C"
    "13.4632.8918 11.426 0 9 0 5.4818 0 2.4382 2.0168.9573 4.9582L3.964 7.29C4.6718 5.1627 "
    "6.6559 3.5795 9 3.5795z'/></svg>"
)


def _page(title: str, body: str, status_code: int = 200) -> HTMLResponse:
    """The whole server-rendered surface: one self-contained card, no external requests.

    Everything the page needs — styles, mark, icons — ships in the document. A connector
    consent screen may be opened in a stripped-down webview, and a half-loaded page asking
    for account access is exactly the thing a user should not be asked to trust.
    """
    return HTMLResponse(
        status_code=status_code,
        content=(
            "<!doctype html><html lang='en'><head><meta charset='utf-8'>"
            "<meta name='viewport' content='width=device-width,initial-scale=1'>"
            "<meta name='robots' content='noindex'>"
            # Named explicitly: this page is not Nuxt, so it inherits none of the web app's
            # head. Without these the client falls back to /favicon.ico and shows whatever
            # icon it already associates with the parent domain. `?v=` is the mark's
            # version, kept in step with the web app's (apps/web/nuxt.config.ts).
            "<link rel='icon' href='/favicon.svg?v=3' type='image/svg+xml'>"
            "<link rel='icon' href='/favicon.ico?v=3' sizes='48x48'>"
            "<link rel='apple-touch-icon' href='/apple-touch-icon.png?v=3'>"
            f"<title>{html.escape(title)}</title>"
            f"<style>{PAGE_STYLE}</style></head>"
            f"<body><main class='card'>"
            f"<div class='head'>{MARK}<h1>{html.escape(title)}</h1></div>"
            f"{body}</main></body></html>"
        ),
    )


# --- discovery ------------------------------------------------------------------------


@router.get("/.well-known/oauth-authorization-server")
async def authorization_server_metadata(settings: AppSettings) -> JSONResponse:
    """RFC 8414 metadata; the issuer is this API's public origin."""
    issuer = settings.app_url
    return JSONResponse(
        {
            "issuer": issuer,
            "authorization_endpoint": f"{issuer}/oauth/authorize",
            "token_endpoint": f"{issuer}/oauth/token",
            "registration_endpoint": f"{issuer}/oauth/register",
            "revocation_endpoint": f"{issuer}/oauth/revoke",
            "scopes_supported": [SCOPE, LIBRARY_SCOPE, ORGANIZE_SCOPE],
            "response_types_supported": ["code"],
            "response_modes_supported": ["query"],
            "grant_types_supported": ["authorization_code", "refresh_token"],
            "token_endpoint_auth_methods_supported": ["none"],
            "code_challenge_methods_supported": [CODE_CHALLENGE_METHOD],
        }
    )


@router.get("/.well-known/oauth-protected-resource")
@router.get("/.well-known/oauth-protected-resource/mcp")
async def protected_resource_metadata(settings: AppSettings) -> JSONResponse:
    """RFC 9728 metadata for the one protected resource: the MCP endpoint (docs/mcp.md).

    Also served under the path-suffixed form, which is where a client that starts from
    `<origin>/mcp` looks first.
    """
    issuer = settings.app_url
    return JSONResponse(
        {
            "resource": f"{issuer}{MCP_PATH}",
            "authorization_servers": [issuer],
            "scopes_supported": [SCOPE, LIBRARY_SCOPE, ORGANIZE_SCOPE],
            "bearer_methods_supported": ["header"],
        }
    )


# --- dynamic client registration ------------------------------------------------------


@router.post("/oauth/register", status_code=201)
async def register(request: Request, db: DbSession, settings: AppSettings):
    """Open DCR (RFC 7591). Public clients only: no secret is issued, PKCE is mandatory."""
    # The settings read's transaction ends before the body (docs/api.md § Database
    # connections).
    await db.commit()
    try:
        body = await request.json()
    except ValueError:
        return _oauth_error(400, "invalid_client_metadata", "Body must be JSON")
    if not isinstance(body, dict):
        return _oauth_error(400, "invalid_client_metadata", "Body must be a JSON object")

    redirect_uris = body.get("redirect_uris")
    if not isinstance(redirect_uris, list) or not all(isinstance(u, str) for u in redirect_uris):
        return _oauth_error(400, "invalid_redirect_uri", "redirect_uris must be a list of strings")

    name = body.get("client_name")
    try:
        client = await register_client(
            db,
            client_name=name if isinstance(name, str) else "",
            redirect_uris=redirect_uris,
            allow_localhost=settings.app_env == "local",
            app_redirect_uri=settings.oauth_app_redirect_uri,
        )
    except RegistrationError as exc:
        return _oauth_error(400, exc.error, exc.description)
    await db.commit()

    return JSONResponse(
        status_code=201,
        headers=NO_STORE,
        content={
            "client_id": client.client_id,
            "client_id_issued_at": int(client.created_at.timestamp()),
            "client_name": client.client_name,
            "redirect_uris": client.redirect_uris,
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
            # What a grant through each of its redirect URIs can hold at most.
            "scope": APP_GRANTED_SCOPE
            if settings.oauth_app_redirect_uri in client.redirect_uris
            else GRANTED_SCOPE,
        },
    )


# --- authorization ---------------------------------------------------------------------


async def _validated_request(
    db: DbSession, settings: Settings, client_id: str, redirect_uri: str
) -> OAuthClient | HTMLResponse:
    """Client and redirect URI checks whose failure must *not* redirect (RFC 6749 § 4.1.2.1).

    The URI is checked against the settings in effect too, not only the client's registered
    list: an app redirect URI registered before `OAUTH_APP_REDIRECT_URI` was emptied or
    changed is handed no code (docs/auth.md § 4, The iOS app).
    """
    client = await get_client(db, client_id) if client_id else None
    if client is None:
        return _page("Unknown client", "<p>This client is not registered here.</p>", 400)
    if redirect_uri not in (client.redirect_uris or []) or not valid_redirect_uri(
        redirect_uri, settings.app_env == "local", settings.oauth_app_redirect_uri
    ):
        return _page(
            "Invalid redirect URI",
            "<p>The redirect URI does not match the one this client registered.</p>",
            400,
        )
    return client


def _redirect(redirect_uri: str, state: str, **params: str) -> RedirectResponse:
    """Back to the client with `params` (an `error` or the `code`) and its `state`, if any."""
    query = {**params, **({"state": state} if state else {})}
    separator = "&" if "?" in redirect_uri else "?"
    return RedirectResponse(f"{redirect_uri}{separator}{urlencode(query)}", status_code=302)


async def _session_user(request: Request, db: DbSession) -> User | None:
    token = request.cookies.get(SESSION_COOKIE)
    return await resolve_session(db, token) if token else None


def _sign_in_page(request: Request, settings: Settings) -> RedirectResponse | HTMLResponse:
    """Send the browser to Google, or offer Apple beside it, remembering the authorize
    request to come back to (docs/auth.md § 4, Signing in first)."""
    if not (
        settings.apple_signin_configured
        or settings.google_oidc_configured
        or settings.dev_login_enabled
    ):
        return _page("Sign in required", "<p>Sign-in is unavailable on this deployment.</p>", 401)
    request.session[POST_LOGIN_KEY] = request.url.path + (
        f"?{request.url.query}" if request.url.query else ""
    )
    if settings.google_oidc_configured and not settings.apple_signin_configured:
        return RedirectResponse("/api/auth/login", status_code=302)

    buttons = ""
    if settings.apple_signin_configured:
        buttons += (
            f"<a class='apple' href='/api/auth/apple/login'>{APPLE_MARK}Sign in with Apple</a>"
        )
    if settings.google_oidc_configured:
        buttons += f"<a class='google' href='/api/auth/login'>{GOOGLE_MARK}Sign in with Google</a>"
    dev_form = ""
    if settings.dev_login_enabled:
        # The dev login as a button, for a sign-in sheet with no web app beside it
        # (docs/auth.md § 4, Without Google).
        form_token = secrets.token_urlsafe(16)
        request.session[DEV_LOGIN_FORM_KEY] = form_token
        dev_form = (
            "<form method='post' action='/api/auth/dev-login/form'>"
            f"<input type='hidden' name='token' value='{form_token}'>"
            "<div class='actions'><button class='approve' type='submit'>"
            "Continue as dev@localhost</button></div></form>"
        )
    if not buttons:
        return _page(
            "Sign in required",
            f"<p>This deployment has no Google sign-in configured.</p>{dev_form}",
            401,
        )
    return _page("Sign in to Ema Paper", f"<div class='signin'>{buttons}</div>{dev_form}", 401)


@router.get("/oauth/authorize")
async def authorize(
    request: Request,
    db: DbSession,
    settings: AppSettings,
    client_id: str = "",
    redirect_uri: str = "",
    response_type: str = "",
    code_challenge: str = "",
    code_challenge_method: str = "",
    state: str = "",
):
    """Consent screen for a signed-in user; anything else is a redirect or an error page.

    `resource` (RFC 8707) is accepted and ignored: this AS protects exactly one resource.
    So is `scope`: a grant always holds all three scopes (docs/auth.md § 4).
    """
    client = await _validated_request(db, settings, client_id, redirect_uri)
    if isinstance(client, HTMLResponse):
        return client
    if response_type != "code":
        return _redirect(redirect_uri, state, error="unsupported_response_type")
    if not code_challenge or code_challenge_method != CODE_CHALLENGE_METHOD:
        return _redirect(redirect_uri, state, error="invalid_request")

    user = await _session_user(request, db)
    if user is None:
        return _sign_in_page(request, settings)

    consent_token = secrets.token_urlsafe(16)
    request.session[CONSENT_STATE_KEY] = consent_token
    fields = {
        "client_id": client_id,
        "redirect_uri": redirect_uri,
        "state": state,
        "code_challenge": code_challenge,
        "consent_token": consent_token,
    }
    hidden = "".join(
        f"<input type='hidden' name='{name}' value='{html.escape(value)}'>"
        for name, value in fields.items()
    )
    # The app's request is told by its redirect URI, and its consent page says what its
    # fourth scope adds (docs/auth.md § 4, The iOS app).
    is_app = bool(settings.oauth_app_redirect_uri) and (
        redirect_uri == settings.oauth_app_redirect_uri
    )
    reach = (
        "<p class='note'>It will be able to do what you do in Ema Paper, except buying: "
        "upload, edit, organize and delete your Files, talk to the agent about them, change "
        "your settings, skills and memories, and see and revoke your API keys. It can delete "
        "your account when you ask it to. It cannot create an API key, buy a plan or credits, "
        "redeem a code, or reach the operator console.</p>"
        "<p class='terms'>Every page it parses and every answer of the agent uses credits "
        "from your plan, the same as on the web.</p>"
        if is_app
        else "<p class='note'>It will be able to submit documents and file them into your "
        "Files folders, read your Files library, save the text and notes of its documents, "
        "and organize your Files: make folders, move, rename and copy items, move them to "
        "the Trash and put them back. It cannot delete anything for good, or reach your "
        "settings, API keys or billing.</p>"
        "<p class='terms'>Every page it parses uses credits from your plan, the same as a "
        "parse in the app.</p>"
    )
    body = (
        f"<p><strong>{html.escape(client.client_name)}</strong> wants to use Ema Paper as "
        f"<code>{html.escape(user.email)}</code>.</p>"
        f"{reach}"
        f"<form method='post' action='/oauth/authorize'>{hidden}"
        "<div class='actions'>"
        "<button class='deny' name='decision' value='deny' type='submit'>Deny</button>"
        "<button class='approve' name='decision' value='approve' type='submit'>Approve</button>"
        "</div></form>"
    )
    return _page("Authorize app" if is_app else "Authorize connector", body)


@router.post("/oauth/authorize")
async def authorize_decision(
    request: Request,
    db: DbSession,
    settings: AppSettings,
    consent_token: Annotated[str, Form()] = "",
    decision: Annotated[str, Form()] = "",
    client_id: Annotated[str, Form()] = "",
    redirect_uri: Annotated[str, Form()] = "",
    state: Annotated[str, Form()] = "",
    code_challenge: Annotated[str, Form()] = "",
):
    """Approve or deny. The consent token pairs with the session cookie against CSRF."""
    expected = request.session.pop(CONSENT_STATE_KEY, None)
    if not expected or not secrets.compare_digest(expected, consent_token):
        return _page("Expired form", "<p>Start the sign-in again.</p>", 400)

    client = await _validated_request(db, settings, client_id, redirect_uri)
    if isinstance(client, HTMLResponse):
        return client
    user = await _session_user(request, db)
    if user is None:
        return _page("Sign in required", "<p>Your session expired. Sign in and retry.</p>", 401)
    if decision != "approve":
        return _redirect(redirect_uri, state, error="access_denied")

    is_app = bool(settings.oauth_app_redirect_uri) and (
        redirect_uri == settings.oauth_app_redirect_uri
    )
    code = await issue_code(
        db,
        client=client,
        user=user,
        redirect_uri=redirect_uri,
        code_challenge=code_challenge,
        scope=APP_GRANTED_SCOPE if is_app else GRANTED_SCOPE,
    )
    await db.commit()
    return _redirect(redirect_uri, state, code=code)


# --- token -----------------------------------------------------------------------------


@router.post("/oauth/token")
async def token(
    request: Request,
    db: DbSession,
    settings: AppSettings,
    grant_type: Annotated[str, Form()] = "",
    code: Annotated[str, Form()] = "",
    code_verifier: Annotated[str, Form()] = "",
    redirect_uri: Annotated[str | None, Form()] = None,
    refresh_token: Annotated[str, Form()] = "",
    client_id: Annotated[str, Form()] = "",
    subject_token: Annotated[str, Form()] = "",
    subject_token_type: Annotated[str, Form()] = "",
    provider: Annotated[str, Form()] = "",
    nonce: Annotated[str, Form()] = "",
    authorization_code: Annotated[str, Form()] = "",
):
    """Code + PKCE, a refresh token, or the app's provider ID token in, an access/refresh
    pair out (docs/auth.md § 4)."""
    client = await get_client(db, client_id) if client_id else None
    if client is None:
        return _oauth_error(401, "invalid_client", "Unknown client_id")

    if grant_type == "authorization_code":
        if not code or not code_verifier:
            return _oauth_error(400, "invalid_request", "code and code_verifier are required")
        issued = await exchange_code(
            db,
            code=code,
            code_verifier=code_verifier,
            client_id=client_id,
            redirect_uri=redirect_uri,
        )
    elif grant_type == "refresh_token":
        if not refresh_token:
            return _oauth_error(400, "invalid_request", "refresh_token is required")
        issued = await refresh_tokens(db, refresh_token=refresh_token, client_id=client_id)
    elif grant_type == TOKEN_EXCHANGE:
        if not settings.oauth_app_redirect_uri or (
            settings.oauth_app_redirect_uri not in client.redirect_uris
        ):
            return _oauth_error(400, "unauthorized_client", "Only the app signs in natively")
        if subject_token_type != ID_TOKEN_TYPE or not subject_token or not nonce:
            return _oauth_error(
                400, "invalid_request", "subject_token, its id_token type and nonce are required"
            )
        if provider == "apple" and settings.apple_native_configured:
            keys_url, issuers, audience = (
                APPLE_KEYS_URL,
                [APPLE_ISSUER],
                settings.apple_bundle_id,
            )
        elif provider == "google" and settings.google_native_configured:
            keys_url, issuers, audience = (
                GOOGLE_KEYS_URL,
                GOOGLE_ISSUERS,
                settings.google_ios_client_id,
            )
        else:
            return _oauth_error(400, "invalid_request", "This provider cannot sign in here")
        try:
            claims = await verify_id_token(
                subject_token, keys_url=keys_url, issuers=issuers, audience=audience, nonce=nonce
            )
            apple_refresh = (
                await redeem_apple_code(settings, authorization_code, claims["sub"])
                if provider == "apple" and authorization_code
                else None
            )
        except NativeSignInError:
            return _oauth_error(400, "invalid_grant", "The sign-in could not be verified")
        if provider == "apple":
            verified = claims_bool(claims, "email_verified")
            user = await upsert_apple_user(
                db, claims, None, settings, app_refresh_token=apple_refresh
            )
        else:
            verified = claims.get("email_verified") is True
            user = await upsert_user(
                db,
                claims["sub"],
                claims["email"],
                claims.get("name"),
                claims.get("picture"),
                verified,
            )
        await join_owner_group(
            db,
            settings,
            user,
            verified=verified,
            ip=request.client.host if request.client else None,
        )
        # The app's four scopes, with no code (docs/auth.md § 4, Native sign-in).
        issued = await issue_tokens(
            db, client_id=client_id, user_id=user.id, scope=APP_GRANTED_SCOPE
        )
    else:
        return _oauth_error(
            400,
            "unsupported_grant_type",
            f"Use authorization_code, refresh_token or {TOKEN_EXCHANGE}",
        )

    if issued is None:
        await db.rollback()
        return _oauth_error(400, "invalid_grant", "The grant is invalid, expired or already used")
    await db.commit()
    return _token_answer(issued)


def _token_answer(issued: IssuedTokens) -> JSONResponse:
    return JSONResponse(
        headers=NO_STORE,
        content={
            "access_token": issued.access_token,
            "token_type": "Bearer",
            "expires_in": issued.expires_in,
            "refresh_token": issued.refresh_token,
            "scope": issued.scope,
        },
    )


@router.post("/oauth/revoke")
async def revoke(
    db: DbSession,
    token: Annotated[str, Form()] = "",
    client_id: Annotated[str, Form()] = "",
):
    """RFC 7009: the app's sign-out. A live access or refresh token of `client_id` ends
    every live token that client holds for that user; anything else changes nothing and is
    answered the same 200, as the RFC asks (docs/auth.md § 4)."""
    if token and client_id:
        await revoke_client_grants(db, presented=token, client_id=client_id)
        await db.commit()
    return JSONResponse(headers=NO_STORE, content={})
