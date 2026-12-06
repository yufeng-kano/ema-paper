"""Web session auth round trip and the dev-login guard (docs/auth.md § 1)."""

from __future__ import annotations

import pytest
from httpx import AsyncClient

from sightread.auth.sessions import SESSION_COOKIE
from sightread.config import Settings

from .conftest import CSRF_HEADERS


async def test_healthz_needs_no_database(client: AsyncClient) -> None:
    response = await client.get("/healthz")
    assert response.status_code == 200
    assert response.json() == {"ok": True}


async def test_dev_login_round_trip(make_client) -> None:
    # An https origin: the cookie keeps `Secure` everywhere but the dev login on plain http
    # (docs/auth.md § 1).
    client = make_client(app_url="https://localhost:8000")
    login = await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)
    assert login.status_code == 200
    assert login.json()["user"]["email"] == "dev@localhost"

    cookie = login.cookies[SESSION_COOKIE]
    assert cookie
    set_cookie = login.headers["set-cookie"]
    assert "HttpOnly" in set_cookie
    assert "Secure" in set_cookie
    assert "SameSite=lax" in set_cookie

    plain = await make_client().post("/api/auth/dev-login", headers=CSRF_HEADERS)
    assert "Secure" not in plain.headers["set-cookie"]

    me = await client.get("/api/me")
    assert me.status_code == 200
    body = me.json()
    assert body["user"]["email"] == "dev@localhost"
    assert set(body) == {
        "user",
        "limits",
        "plan",
        "credits_remaining",
        "period_end",
        "chat_min_credits",
        "pack_checkout_available",
        "auto_convert",
        "default_view",
        "console",
    }
    # The operator console is off without OWNER_EMAILS (docs/admin.md).
    assert body["console"] is False

    logout = await client.post("/api/auth/logout", headers=CSRF_HEADERS)
    assert logout.status_code == 204

    after = await client.get("/api/me")
    assert after.status_code == 401
    assert after.json() == {"error": {"type": "auth", "message": "Not signed in"}}


async def test_session_cookie_is_not_reusable_after_logout(client: AsyncClient) -> None:
    await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)
    stolen = client.cookies[SESSION_COOKIE]
    await client.post("/api/auth/logout", headers=CSRF_HEADERS)

    client.cookies.set(SESSION_COOKIE, stolen, domain="testserver")
    replayed = await client.get("/api/me")
    assert replayed.status_code == 401


async def test_anonymous_control_plane_is_rejected(client: AsyncClient) -> None:
    response = await client.get("/api/keys")
    assert response.status_code == 401
    assert response.json() == {"error": {"type": "auth", "message": "Not signed in"}}


@pytest.mark.parametrize(
    ("app_env", "auth_dev_mode"),
    [("production", True), ("local", False)],
)
async def test_dev_login_route_does_not_exist(
    make_client, app_env: str, auth_dev_mode: bool
) -> None:
    client = make_client(app_env=app_env, auth_dev_mode=auth_dev_mode)
    response = await client.post("/api/auth/dev-login", headers=CSRF_HEADERS)
    assert response.status_code == 404


def test_every_locale_of_the_web_app_has_a_prefix_by_default() -> None:
    """Both of the web app's locales live under a prefix (docs/web.md § Search engines),
    so an English sign-in returns to `/en`, never to the bare root that redirects by the
    browser's language."""
    settings = Settings(web_url="https://sightread.example")

    assert settings.web_url_for_locale("en") == "https://sightread.example/en"
    assert settings.web_url_for_locale("zh-TW") == "https://sightread.example/zh-TW"


def test_an_unlisted_locale_falls_back_to_the_default_root() -> None:
    """The value arrives in a query string, so anything outside the allowlist is ignored
    rather than pasted into the destination — that is what stops it being an open
    redirect."""
    settings = Settings(web_url="https://sightread.example")

    for hostile in ("", "ja", "..", "../../evil", "//evil.example", "https://evil.example"):
        assert settings.web_url_for_locale(hostile) == "https://sightread.example"


def test_a_trailing_slash_on_the_public_origins_is_ignored() -> None:
    """`APP_URL=https://x/` must still give Google the redirect URI registered for it, and
    a sign-in return must not land on `https://x//en`."""
    settings = Settings(app_url=" https://api.example/ ", web_url="https://sightread.example/")

    assert settings.app_url == "https://api.example"
    assert settings.web_url == "https://sightread.example"
    assert settings.web_url_for_locale("en") == "https://sightread.example/en"
    assert settings.web_url_for_locale("ja") == "https://sightread.example"
