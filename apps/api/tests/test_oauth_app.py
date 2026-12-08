"""The iOS app's sign-in and its bearer on the control plane (docs/auth.md § 4, The iOS
app; docs/api.md § The app's bearer)."""

from __future__ import annotations

import re

import pytest
from httpx import AsyncClient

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
    assert "reasoning effort" in pages[APP_REDIRECT_URI]


async def test_the_app_token_opens_its_control_plane_routes_and_no_others(make_client) -> None:
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    tokens = await app_tokens(client)
    # The app holds no session cookie: only the token speaks from here on.
    client.cookies.clear()
    headers = {**bearer(tokens["access_token"]), **CSRF_HEADERS}

    me = await client.get("/api/me", headers=headers)
    assert me.status_code == 200
    assert me.json()["user"]["email"] == "dev@localhost"
    assert (await client.get("/api/library/conversations", headers=headers)).status_code == 200
    created = await client.post("/api/library/conversations", headers=headers)
    assert created.status_code == 201
    # The data plane takes the same token.
    assert (await client.get("/v1/library", headers=headers)).status_code == 200

    for method, path in (
        ("GET", "/api/keys"),
        ("POST", "/api/keys"),
        ("GET", "/api/billing"),
        ("GET", "/api/sandbox"),
        ("GET", "/api/library"),
    ):
        refused = await client.request(method, path, headers=headers)
        assert refused.status_code == 401, (method, path)


async def test_the_app_token_reads_the_agents_and_sets_only_the_chat_effort(make_client) -> None:
    client = make_client(oauth_app_redirect_uri=APP_REDIRECT_URI)
    assert (await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)).status_code == 200
    tokens = await app_tokens(client)
    client.cookies.clear()
    headers = {**bearer(tokens["access_token"]), **CSRF_HEADERS}

    agents = await client.get("/api/agents", headers=headers)
    assert agents.status_code == 200
    chat = next(agent for agent in agents.json()["agents"] if agent["name"] == "chat")
    assert chat["settings"]["effort"] == "medium"

    saved = await client.put("/api/agents/chat/settings", headers=headers, json={"effort": "high"})
    assert saved.status_code == 200, saved.text
    assert saved.json()["effort"] == "high"
    assert (
        await client.put("/api/agents/chat/settings", headers=headers, json={"effort": "huge"})
    ).status_code == 400

    for agent, body in (
        ("chat", {"effort": "low", "instructions": "Be terse"}),
        ("chat", {"prompt": "x"}),
        ("chat", {"memory_paused": True}),
        ("chat", {"effort": None}),
        ("chat", {}),
        ("check", {"effort": "low"}),
        ("parse", {"auto_convert": True}),
    ):
        refused = await client.put(f"/api/agents/{agent}/settings", headers=headers, json=body)
        assert refused.status_code == 403, (agent, body)
    agents = await client.get("/api/agents", headers=headers)
    chat = next(agent for agent in agents.json()["agents"] if agent["name"] == "chat")
    assert chat["settings"]["effort"] == "high"
    assert chat["settings"]["instructions"] is None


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
        for path in ("/api/me", "/api/library/conversations", "/api/agents/chat/models"):
            refused = await client.get(path, headers=bearer(credential))
            assert refused.status_code == 401, path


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
