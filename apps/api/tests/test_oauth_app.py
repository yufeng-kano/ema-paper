"""The iOS app's sign-in and its bearer on the control plane (docs/auth.md § 4, The iOS
app; docs/api.md § The app's bearer)."""

from __future__ import annotations

import re

import pytest
from fastapi.routing import APIRoute
from httpx import AsyncClient

from sightread.auth.deps import require_app_caller
from sightread.main import create_app
from tests.conftest import CSRF_HEADERS, base_settings
from tests.connector_helpers import (
    VERIFIER,
    authorize_code,
    oauth_connected,
    register_client,
    token_request,
)
from tests.helpers import bearer

APP_REDIRECT_URI = "emapaper://oauth/callback"


async def app_tokens(client: AsyncClient) -> dict:
    """The app's flow on a signed-in browser, to a token pair."""
    client_id = (await register_client(client, APP_REDIRECT_URI)).json()["client_id"]
    code = await authorize_code(client, client_id, APP_REDIRECT_URI)
    tokens = await token_request(
        client,
        grant_type="authorization_code",
        code=code,
        code_verifier=VERIFIER,
        client_id=client_id,
        redirect_uri=APP_REDIRECT_URI,
    )
    assert tokens.status_code == 200, tokens.text
    return {"client_id": client_id, **tokens.json()}


async def test_a_private_scheme_is_refused_unless_it_is_the_configured_one(make_client) -> None:
    unset = make_client()
    assert (await register_client(unset, APP_REDIRECT_URI)).status_code == 400

    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    assert (await register_client(client, APP_REDIRECT_URI)).status_code == 201
    for uri in ("emapaper://oauth/other", "otherapp://oauth/callback", APP_REDIRECT_URI + "?x=1"):
        assert (await register_client(client, uri)).status_code == 400, uri


async def test_the_app_grant_holds_chat_and_keeps_it_through_a_refresh(make_client) -> None:
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    tokens = await app_tokens(client)
    assert tokens["scope"] == "parse library organize chat"

    rotated = await token_request(
        client,
        grant_type="refresh_token",
        refresh_token=tokens["refresh_token"],
        client_id=tokens["client_id"],
    )
    assert rotated.json()["scope"] == "parse library organize chat"


async def test_the_app_consent_page_names_the_agent(make_client) -> None:
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    pages = {}
    for uri in (APP_REDIRECT_URI, "https://claude.ai/api/mcp/auth_callback"):
        client_id = (await register_client(client, uri)).json()["client_id"]
        pages[uri] = (
            await client.get(
                "/oauth/authorize",
                params={
                    "response_type": "code",
                    "client_id": client_id,
                    "redirect_uri": uri,
                    "code_challenge": "c" * 43,
                    "code_challenge_method": "S256",
                },
            )
        ).text
    assert "talk to the agent" in pages[APP_REDIRECT_URI]
    assert "talk to the agent" not in pages["https://claude.ai/api/mcp/auth_callback"]
    # Only the app may delete the account, and only its page says so.
    assert "delete your account" in pages[APP_REDIRECT_URI]
    assert "delete your account" not in pages["https://claude.ai/api/mcp/auth_callback"]
    assert "except buying" in pages[APP_REDIRECT_URI]
    # It sees and revokes the keys, and says it cannot create one (docs/auth.md § 4).
    assert "see and revoke your API keys" in pages[APP_REDIRECT_URI]
    assert "cannot create an API key" in pages[APP_REDIRECT_URI]


async def signed_in_app(make_client, **settings) -> tuple[AsyncClient, dict]:
    """The app's client after sign-in: no session cookie, only the token's headers."""
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI, **settings)
    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    tokens = await app_tokens(client)
    # The app holds no session cookie: only the token speaks from here on.
    client.cookies.clear()
    return client, {**bearer(tokens["access_token"]), **CSRF_HEADERS}


# The control-plane routes the app's token never opens (docs/api.md § The app's bearer):
# buying, redeeming and creating an API key, which would outlive a leaked token. The console
# and `/api/auth/*` are refused by prefix.
SESSION_ONLY = {
    ("POST", "/api/keys"),
    ("POST", "/api/billing/checkout"),
    ("POST", "/api/billing/packs/checkout"),
    ("POST", "/api/billing/portal"),
    ("POST", "/api/billing/redeem"),
}
# Routes that read no credential at all.
PUBLIC = {
    ("GET", "/api/site"),
    ("GET", "/api/billing/catalog"),
    ("POST", "/api/billing/pay-webhook"),
}


def _api_routes(routes) -> list[APIRoute]:
    """Every route an app serves. FastAPI keeps an included router whole, as one entry that
    holds the router, so the walk goes into each."""
    found = []
    for route in routes:
        if isinstance(route, APIRoute):
            found.append(route)
            continue
        router = getattr(route, "original_router", None)
        found += _api_routes(router.routes if router is not None else getattr(route, "routes", []))
    return found


def _calls(dependant) -> set:
    found = set()
    for dependency in dependant.dependencies:
        found.add(dependency.call)
        found |= _calls(dependency)
    return found


def test_every_control_plane_route_but_buying_the_console_and_sign_in_takes_the_app_token(
    tmp_path,
) -> None:
    """A route added later is held to the rule too: it takes the app's caller (`AppUser` or
    `AppCaller`) unless it is one the doc keeps to the cookie."""
    app = create_app(
        base_settings(
            owner_emails="dev@localhost",
            oauth_app_redirect_uri=APP_REDIRECT_URI,
            workspaces_dir=str(tmp_path / "w"),
            upload_dir=str(tmp_path / "u"),
            figures_dir=str(tmp_path / "f"),
        )
    )
    opened, closed = set(), set()
    for route in _api_routes(app.routes):
        if not route.path.startswith("/api/"):
            continue
        for method in route.methods:
            key = (method, route.path)
            if key in PUBLIC:
                continue
            calls = _calls(route.dependant)
            if require_app_caller in calls:
                opened.add(key)
            else:
                closed.add(key)
    assert opened, "no route takes the app's token"
    assert any(path.startswith("/api/admin") for _, path in closed), "the console is mounted"
    for method, path in closed:
        assert (method, path) in SESSION_ONLY or path.startswith(("/api/admin", "/api/auth/")), (
            method,
            path,
        )
    assert not {key for key in opened if key in SESSION_ONLY}
    assert not {path for _, path in opened if path.startswith(("/api/admin", "/api/auth/"))}
    # What the app's sections need, opened (docs/api.md § The app's bearer).
    for key in (
        ("GET", "/api/billing"),
        ("GET", "/api/sandbox"),
        ("GET", "/api/keys"),
        ("DELETE", "/api/keys/{key_id}"),
        ("PUT", "/api/me/preferences"),
        ("GET", "/api/skills"),
        ("POST", "/api/subagents"),
        ("DELETE", "/api/memories"),
        ("DELETE", "/api/library/trash"),
        ("DELETE", "/api/library/documents/{document_id}"),
        ("POST", "/api/library/documents"),
        ("POST", "/api/library/documents/new"),
        ("PUT", "/api/library/documents/{document_id}/content"),
        ("POST", "/api/library/documents/{document_id}/revisions/{commit}/revert"),
        ("POST", "/api/library/images"),
        ("POST", "/api/library/documents/{document_id}/retry"),
        ("POST", "/api/library/documents/{document_id}/reconvert"),
        ("PUT", "/api/conversations/{conversation_id}"),
        ("POST", "/api/conversations/{conversation_id}/messages/{message_id}/edit"),
    ):
        assert key in opened, key


async def test_the_app_token_opens_the_control_plane_but_buying_and_the_console(
    make_client,
) -> None:
    client, headers = await signed_in_app(make_client, owner_emails="dev@localhost")

    me = await client.get("/api/me", headers=headers)
    assert me.status_code == 200
    assert me.json()["user"]["email"] == "dev@localhost"
    assert (await client.get("/api/library/conversations", headers=headers)).status_code == 200
    created = await client.post("/api/library/conversations", headers=headers)
    assert created.status_code == 201
    # The data plane takes the same token.
    assert (await client.get("/v1/library", headers=headers)).status_code == 200

    for path in ("/api/billing", "/api/sandbox", "/api/library", "/api/skills", "/api/memories"):
        assert (await client.get(path, headers=headers)).status_code == 200, path
    # The app lists the keys and revokes one, but never creates one: a leaked token would
    # otherwise mint a credential that outlives it.
    refused = await client.post("/api/keys", headers=headers, json={"name": "from the app"})
    assert refused.status_code == 401
    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    made = await client.post("/api/keys", headers=CSRF_HEADERS, json={"name": "from the web"})
    assert made.status_code == 201
    client.cookies.clear()
    keys = (await client.get("/api/keys", headers=headers)).json()["keys"]
    assert [row["name"] for row in keys] == ["from the web"]
    assert (await client.delete(f"/api/keys/{keys[0]['id']}", headers=headers)).status_code == 204
    assert (await client.get("/api/keys", headers=headers)).json()["keys"] == []
    assert (await client.get("/v1/library", headers=bearer(made.json()["key"]))).status_code == 401
    view = await client.put(
        "/api/me/preferences", headers=headers, json={"default_view": "markdown"}
    )
    assert view.status_code == 200
    document = await client.post(
        "/api/library/documents/new", headers=headers, json={"name": "Notes"}
    )
    assert document.status_code == 201, document.text
    document_id = document.json()["id"]
    assert (
        await client.post(f"/api/library/documents/{document_id}/trash", headers=headers)
    ).status_code == 200
    assert (await client.delete("/api/library/trash", headers=headers)).status_code == 204
    assert (await client.get("/api/library", headers=headers)).json()["trash"]["documents"] == []

    # Buying, redeeming, the console and the web session's routes stay the cookie's. Each is
    # refused for the credential, before the body or the payment service is read.
    for method, path in (*SESSION_ONLY, ("GET", "/api/admin/me"), ("GET", "/api/admin/overview")):
        refused = await client.request(method, path, headers=headers, json={})
        assert refused.status_code == 401, (method, path, refused.text)
    # The web's logout ends a session, and the token is none: the app signs out at
    # /oauth/revoke.
    assert (await client.post("/api/auth/logout", headers=headers)).status_code == 204
    assert (await client.get("/api/me", headers=headers)).status_code == 200


PURCHASE_FLAGS = {"checkout_available", "pack_checkout_available", "pay_reachable"}


async def test_the_app_token_reads_billing_without_the_purchase_flags(make_client) -> None:
    """The app offers no purchase (App Store Review Guideline 3.1.1): its token reads the
    plan and the balance, never whether a purchase could start; the web session still does
    (docs/api.md § The app's bearer)."""
    client, headers = await signed_in_app(make_client)

    by_app = await client.get("/api/billing", headers=headers)
    assert by_app.status_code == 200
    assert not PURCHASE_FLAGS & by_app.json().keys()
    assert {"plan", "period", "packs", "credits_available", "rates"} <= by_app.json().keys()

    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    by_web = await client.get("/api/billing")
    assert by_web.status_code == 200
    assert by_web.json().keys() >= PURCHASE_FLAGS
    assert by_web.json().keys() - PURCHASE_FLAGS == by_app.json().keys()


async def test_the_app_token_sets_every_agent_setting(make_client) -> None:
    client, headers = await signed_in_app(make_client)

    agents = await client.get("/api/agents", headers=headers)
    assert agents.status_code == 200
    chat = next(agent for agent in agents.json()["agents"] if agent["name"] == "chat")
    assert chat["settings"]["effort"] == "medium"

    for agent, body in (
        ("chat", {"effort": "high", "instructions": "Be terse"}),
        ("chat", {"prompt": "Read closely."}),
        ("chat", {"memory_paused": True}),
        ("check", {"effort": "low"}),
        ("parse", {"auto_convert": True}),
    ):
        saved = await client.put(f"/api/agents/{agent}/settings", headers=headers, json=body)
        assert saved.status_code == 200, (agent, body, saved.text)
    # The settings' own checks still answer the app as they answer the web.
    assert (
        await client.put("/api/agents/chat/settings", headers=headers, json={"effort": "huge"})
    ).status_code == 400
    assert (
        await client.put("/api/agents/parse/settings", headers=headers, json={"instructions": "x"})
    ).status_code == 400

    agents = {
        agent["name"]: agent["settings"]
        for agent in (await client.get("/api/agents", headers=headers)).json()["agents"]
    }
    assert agents["chat"]["effort"] == "high"
    assert agents["chat"]["instructions"] == "Be terse"
    assert agents["chat"]["prompt"] == "Read closely."
    assert agents["chat"]["memory_paused"] is True
    assert agents["check"]["effort"] == "low"
    assert agents["parse"]["auto_convert"] is True


async def test_a_mutation_without_the_header_is_refused_for_the_app_token(make_client) -> None:
    client, headers = await signed_in_app(make_client)
    token_only = {"Authorization": headers["Authorization"]}

    for method, path, body in (
        ("DELETE", "/api/keys/1", None),
        ("PUT", "/api/agents/chat/settings", {"effort": "high"}),
        ("POST", "/api/skills", {"name": "mine", "description": "d", "body": "b"}),
        ("DELETE", "/api/library/trash", None),
    ):
        refused = await client.request(method, path, headers=token_only, json=body)
        assert refused.status_code == 403, (method, path)
        assert refused.json()["error"]["type"] == "auth"
    assert (await client.get("/api/keys", headers=headers)).json()["keys"] == []
    agents = (await client.get("/api/agents", headers=headers)).json()["agents"]
    assert next(a for a in agents if a["name"] == "chat")["settings"]["effort"] == "medium"


async def test_the_app_token_deletes_the_account(make_client) -> None:
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    tokens = await app_tokens(client)
    client.cookies.clear()
    headers = bearer(tokens["access_token"])

    # A mutation without the header is refused before the token is read.
    assert (await client.delete("/api/account", headers=headers)).status_code == 403
    deleted = await client.delete("/api/account", headers={**headers, **CSRF_HEADERS})
    assert deleted.status_code == 204
    # The grant went with the account.
    assert (await client.get("/api/me", headers=headers)).status_code == 401
    refreshed = await token_request(
        client,
        grant_type="refresh_token",
        refresh_token=tokens["refresh_token"],
        client_id=tokens["client_id"],
    )
    assert refreshed.status_code == 400


async def test_a_connector_token_and_an_api_key_do_not_open_the_app_routes(make_client) -> None:
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    _, connector = await oauth_connected(client)
    key = (await client.post("/api/keys", json={"name": "k"}, headers=CSRF_HEADERS)).json()["key"]
    client.cookies.clear()

    for credential in (connector["access_token"], key):
        for path in (
            "/api/me",
            "/api/library/conversations",
            "/api/agents/chat/models",
            "/api/library",
            "/api/keys",
            "/api/billing",
            "/api/skills",
        ):
            refused = await client.get(path, headers=bearer(credential))
            assert refused.status_code == 401, path
        refused = await client.put(
            "/api/agents/chat/settings",
            headers={**bearer(credential), **CSRF_HEADERS},
            json={"effort": "high"},
        )
        assert refused.status_code == 401


@pytest.mark.parametrize(
    "uri",
    ["https://claude.ai/api/mcp/auth_callback", "http://localhost/cb", "no-scheme", "app://x#f"],
)
def test_the_setting_is_refused_unless_it_is_a_private_scheme(uri: str) -> None:
    with pytest.raises(ValueError, match="OAUTH_APP_REDIRECT_URI"):
        base_settings(oauth_app_redirect_uri=uri)


async def test_emptying_the_setting_turns_the_app_off(make_client) -> None:
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    tokens = await app_tokens(client)

    # The same database behind an app whose setting is empty.
    off = make_client()
    assert (await off.get("/api/me", headers=bearer(tokens["access_token"]))).status_code == 401
    assert (await off.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    refused = await off.get(
        "/oauth/authorize",
        params={
            "response_type": "code",
            "client_id": tokens["client_id"],
            "redirect_uri": APP_REDIRECT_URI,
            "code_challenge": "c" * 43,
            "code_challenge_method": "S256",
        },
    )
    assert refused.status_code == 400


async def test_revoking_ends_the_client_tokens_for_that_user_only(make_client) -> None:
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    phone = await app_tokens(client)
    tablet = await app_tokens(client)
    client.cookies.clear()

    # Another client cannot revoke the phone's token, and the answer does not say so.
    foreign = await client.post(
        "/oauth/revoke", data={"token": phone["access_token"], "client_id": tablet["client_id"]}
    )
    assert foreign.status_code == 200
    assert (await client.get("/api/me", headers=bearer(phone["access_token"]))).status_code == 200

    revoked = await client.post(
        "/oauth/revoke", data={"token": phone["refresh_token"], "client_id": phone["client_id"]}
    )
    assert revoked.status_code == 200
    assert (await client.get("/api/me", headers=bearer(phone["access_token"]))).status_code == 401
    refreshed = await token_request(
        client,
        grant_type="refresh_token",
        refresh_token=phone["refresh_token"],
        client_id=phone["client_id"],
    )
    assert refreshed.json()["error"] == "invalid_grant"
    assert (await client.get("/api/me", headers=bearer(tablet["access_token"]))).status_code == 200


async def test_the_sign_in_page_offers_the_dev_login_and_returns_to_the_request(
    make_client,
) -> None:
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    client_id = (await register_client(client, APP_REDIRECT_URI)).json()["client_id"]
    params = {
        "response_type": "code",
        "client_id": client_id,
        "redirect_uri": APP_REDIRECT_URI,
        "code_challenge": "c" * 43,
        "code_challenge_method": "S256",
    }
    page = await client.get("/oauth/authorize", params=params)
    assert page.status_code == 401
    token = re.search(r"name='token' value='([^']+)'", page.text).group(1)

    # A form another site posts holds no token of this browser's.
    forged = await client.post("/api/auth/dev-login/form", data={"token": "guess"})
    assert forged.status_code == 403

    page = await client.get("/oauth/authorize", params=params)
    token = re.search(r"name='token' value='([^']+)'", page.text).group(1)
    signed_in = await client.post("/api/auth/dev-login/form", data={"token": token})
    assert signed_in.status_code == 303
    assert signed_in.headers["location"].startswith("/oauth/authorize?")
    consent = await client.get(signed_in.headers["location"])
    assert consent.status_code == 200
    assert "dev@localhost" in consent.text


async def test_the_dev_login_form_does_not_exist_in_production(make_client) -> None:
    client = make_client(app_env="production", secret_key="x" * 32, auth_dev_mode=True)
    assert (await client.post("/api/auth/dev-login/form", data={"token": "t"})).status_code == 404


def test_cookies_lose_secure_only_for_the_dev_login_on_plain_http() -> None:
    assert not base_settings(app_url="http://localhost:8000").cookie_secure
    assert base_settings(app_url="https://localhost:8000").cookie_secure
    assert base_settings(app_url="http://localhost:8000", auth_dev_mode=False).cookie_secure
    assert base_settings(
        app_url="http://localhost:8000", app_env="production", secret_key="x" * 32
    ).cookie_secure
