"""Sign in with Apple (docs/auth.md § Sign in with Apple), with Apple itself stubbed:
nothing leaves the process."""

from __future__ import annotations

from urllib.parse import parse_qs, urlparse

import httpx
import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from httpx import AsyncClient
from joserfc import jwt
from joserfc.jwk import ECKey
from pydantic import ValidationError
from sqlalchemy import select

from sightread.auth import apple
from sightread.db.models import User
from sightread.routes.oauth import APPLE_MARK

from .conftest import CSRF_HEADERS, base_settings
from .connector_helpers import register_client

PRIVATE_KEY = (
    ec.generate_private_key(ec.SECP256R1())
    .private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    )
    .decode("ascii")
)
APPLE = {
    "apple_team_id": "TEAM123456",
    "apple_client_id": "com.example.signin",
    "apple_key_id": "KEY1234567",
    # As `.env` holds it: one line, `\n` for the line breaks.
    "apple_private_key": PRIVATE_KEY.replace("\n", "\\n"),
}
METADATA = {
    "issuer": apple.APPLE_ISSUER,
    "authorization_endpoint": "https://appleid.apple.com/auth/authorize",
    "token_endpoint": "https://appleid.apple.com/auth/token",
    "jwks_uri": "https://appleid.apple.com/auth/keys",
}


def apple_client(make_client, **overrides) -> AsyncClient:
    client = make_client(**APPLE, **overrides)
    oauth_app = client.app.state.oauth.apple

    async def metadata(*args, **kwargs):
        return METADATA

    oauth_app.load_server_metadata = metadata
    return client


async def sign_in(client: AsyncClient, claims: dict, refresh_token: str = "apple-refresh"):  # noqa: S107
    """The real login and callback, Apple's token exchange and ID token answering `claims`.
    The nonce the ID token is checked against must be the one the login sent."""
    started = await client.get("/api/auth/apple/login")
    assert started.status_code == 302, started.text
    sent = parse_qs(urlparse(started.headers["location"]).query)
    oauth_app = client.app.state.oauth.apple

    async def exchange(request):
        return {"access_token": "a", "refresh_token": refresh_token, "id_token": "x"}

    async def id_token(token, nonce):
        assert nonce == sent["nonce"][0]
        return claims

    oauth_app.authorize_access_token = exchange
    oauth_app.parse_id_token = id_token
    return await client.post(
        "/api/auth/apple/finish", data={"code": "c", "state": sent["state"][0]}
    )


async def users(client: AsyncClient) -> list[User]:
    async with client.app.state.sessionmaker() as db:
        return list((await db.execute(select(User).order_by(User.id))).scalars())


def test_the_client_secret_is_signed_by_the_team_key() -> None:
    settings = base_settings(**APPLE)
    token = jwt.decode(apple.client_secret(settings), ECKey.import_key(PRIVATE_KEY))
    assert (token.header["alg"], token.header["kid"]) == ("ES256", "KEY1234567")
    assert token.claims["iss"] == "TEAM123456"
    assert token.claims["sub"] == "com.example.signin"
    assert token.claims["aud"] == "https://appleid.apple.com"
    assert token.claims["exp"] - token.claims["iat"] == apple.CLIENT_SECRET_SECONDS


def test_the_refresh_token_is_stored_unreadable_without_the_secret_key() -> None:
    settings = base_settings(**APPLE)
    sealed = apple.encrypt_refresh_token(settings, "apple-refresh")
    assert "apple-refresh" not in sealed
    assert sealed != apple.encrypt_refresh_token(settings, "apple-refresh")
    assert apple.decrypt_refresh_token(settings, sealed) == "apple-refresh"
    other = base_settings(**APPLE, secret_key="another-secret-key-of-enough-length-0000")
    with pytest.raises(Exception):  # noqa: B017, PT011 - AES-GCM's InvalidTag
        apple.decrypt_refresh_token(other, sealed)


def test_apple_is_configured_whole_or_not_at_all() -> None:
    with pytest.raises(ValidationError, match="all four"):
        base_settings(apple_team_id="TEAM123456")


async def test_the_login_asks_for_a_posted_answer_with_a_nonce_and_no_pkce(
    make_client,
) -> None:
    client = apple_client(make_client)
    started = await client.get("/api/auth/apple/login")
    sent = parse_qs(urlparse(started.headers["location"]).query)
    assert sent["response_mode"] == ["form_post"]
    assert sent["scope"] == ["name email"]
    assert sent["redirect_uri"][0].endswith("/api/auth/apple/callback")
    assert sent["nonce"] and sent["state"]
    assert "code_challenge" not in sent


async def test_the_posted_answer_is_posted_on_without_touching_the_cookie(
    make_client,
) -> None:
    client = apple_client(make_client)
    posted = await client.post(
        "/api/auth/apple/callback",
        data={"code": "c&d", "state": "s'<x>", "user": '{"name":{"firstName":"A"}}'},
    )
    assert posted.status_code == 200
    assert "set-cookie" not in posted.headers
    assert "action='/api/auth/apple/finish'" in posted.text
    assert "name='code' value='c&amp;d'" in posted.text
    assert "name='state' value='s&#x27;&lt;x&gt;'" in posted.text
    # The name Apple posts once is not carried over.
    assert "firstName" not in posted.text
    cancelled = await client.post("/api/auth/apple/callback", data={"error": "cancelled"})
    assert "name='error' value='cancelled'" in cancelled.text
    assert "name='code'" not in cancelled.text


async def test_a_first_sign_in_makes_an_account_and_keeps_the_token_encrypted(
    make_client,
) -> None:
    client = apple_client(make_client)
    signed_in = await sign_in(
        client, {"sub": "apple-1", "email": "reader@example.com", "email_verified": "true"}
    )
    assert signed_in.status_code == 302
    assert "sr_session" in signed_in.headers.get("set-cookie", "")
    me = await client.get("/api/me")
    assert me.json()["user"]["email"] == "reader@example.com"

    [user] = await users(client)
    assert user.apple_sub == "apple-1"
    assert user.google_sub is None
    assert user.apple_refresh_token and "apple-refresh" not in user.apple_refresh_token
    settings = client.app.state.settings
    assert apple.decrypt_refresh_token(settings, user.apple_refresh_token) == "apple-refresh"


async def test_a_verified_address_joins_the_google_account_it_matches(make_client) -> None:
    client = apple_client(make_client)
    async with client.app.state.sessionmaker() as db:
        db.add(User(google_sub="google-1", email=" Reader@Example.com", email_verified=True))
        await db.commit()

    await sign_in(client, {"sub": "apple-1", "email": "reader@example.com", "email_verified": True})
    [user] = await users(client)
    assert (user.google_sub, user.apple_sub) == ("google-1", "apple-1")

    # Found by its Apple `sub` from then on, whatever the address becomes.
    client.cookies.clear()
    await sign_in(client, {"sub": "apple-1", "email": "new@example.com", "email_verified": True})
    [user] = await users(client)
    assert user.email == "new@example.com"


@pytest.mark.parametrize(
    ("google_verified", "claims"),
    [
        (True, {"email_verified": "false"}),
        (True, {"email_verified": "true", "is_private_email": "true"}),
        # An address Google never verified could be anyone's.
        (False, {"email_verified": "true"}),
    ],
)
async def test_an_unverified_or_relay_address_makes_a_new_account(
    make_client, google_verified, claims
) -> None:
    client = apple_client(make_client)
    async with client.app.state.sessionmaker() as db:
        db.add(
            User(google_sub="google-1", email="reader@example.com", email_verified=google_verified)
        )
        await db.commit()

    await sign_in(client, {"sub": "apple-1", "email": "reader@example.com", **claims})
    google, new = await users(client)
    assert google.apple_sub is None
    assert (new.google_sub, new.apple_sub) == (None, "apple-1")


async def test_a_first_google_sign_in_joins_the_apple_account_it_matches(
    make_client, monkeypatch
) -> None:
    client = apple_client(make_client, google_client_id="id", google_client_secret="secret")
    await sign_in(client, {"sub": "apple-1", "email": "r@example.com", "email_verified": "true"})
    client.cookies.clear()

    async def exchange(request):
        return {"userinfo": {"sub": "google-1", "email": "R@example.com", "email_verified": True}}

    monkeypatch.setattr(client.app.state.oauth.google, "authorize_access_token", exchange)
    assert (await client.get("/api/auth/callback")).status_code == 302
    [user] = await users(client)
    assert (user.google_sub, user.apple_sub) == ("google-1", "apple-1")


async def test_cancelling_changes_nothing_and_a_callback_without_a_login_is_refused(
    make_client,
) -> None:
    client = apple_client(make_client)
    await client.get("/api/auth/apple/login")
    cancelled = await client.post("/api/auth/apple/finish", data={"error": "cancelled"})
    assert cancelled.status_code == 302
    assert (
        "set-cookie" not in cancelled.headers
        or "sr_session" not in (cancelled.headers["set-cookie"])
    )
    assert await users(client) == []

    fresh = apple_client(make_client)
    refused = await fresh.post("/api/auth/apple/finish", data={"code": "c", "state": "s"})
    assert refused.status_code == 400


async def test_without_configuration_apple_is_not_offered(make_client) -> None:
    client = make_client()
    assert (await client.get("/api/auth/apple/login")).status_code == 503
    assert (await client.get("/api/site")).json()["apple_sign_in"] is False
    configured = apple_client(make_client)
    assert (await configured.get("/api/site")).json()["apple_sign_in"] is True


async def test_the_authorize_page_offers_both_and_returns_to_the_request(make_client) -> None:
    client = apple_client(make_client, google_client_id="id", google_client_secret="secret")
    client_id = (await register_client(client)).json()["client_id"]
    params = {
        "response_type": "code",
        "client_id": client_id,
        "redirect_uri": "https://claude.ai/api/mcp/auth_callback",
        "code_challenge": "c" * 43,
        "code_challenge_method": "S256",
    }
    page = await client.get("/oauth/authorize", params=params)
    assert page.status_code == 401
    assert "href='/api/auth/apple/login'" in page.text
    assert "href='/api/auth/login'" in page.text
    assert APPLE_MARK in page.text

    signed_in = await sign_in(client, {"sub": "apple-1", "email": "r@example.com"})
    assert signed_in.headers["location"].startswith("/oauth/authorize?")

    # Without Google, on a local stack, the dev login stays beside Apple.
    local = apple_client(make_client)
    client_id = (await register_client(local)).json()["client_id"]
    page = await local.get("/oauth/authorize", params={**params, "client_id": client_id})
    assert "href='/api/auth/apple/login'" in page.text
    assert "href='/api/auth/login'" not in page.text
    assert "Continue as dev@localhost" in page.text


async def test_deleting_the_account_revokes_its_apple_token(make_client, monkeypatch) -> None:
    client = apple_client(make_client)
    await sign_in(client, {"sub": "apple-1", "email": "r@example.com"}, "the-refresh")
    sent: list[httpx.Request] = []

    def answer(request: httpx.Request) -> httpx.Response:
        sent.append(request)
        return httpx.Response(200)

    real = httpx.AsyncClient
    monkeypatch.setattr(
        apple.httpx,
        "AsyncClient",
        lambda **kwargs: real(transport=httpx.MockTransport(answer), **kwargs),
    )
    deleted = await client.delete("/api/account", headers=CSRF_HEADERS)
    assert deleted.status_code == 204
    assert await users(client) == []

    [revocation] = sent
    assert str(revocation.url) == apple.APPLE_REVOKE_URL
    form = parse_qs(revocation.content.decode())
    assert form["token"] == ["the-refresh"]
    assert form["token_type_hint"] == ["refresh_token"]
    assert form["client_id"] == ["com.example.signin"]


async def test_a_revocation_apple_refuses_does_not_hold_the_deletion_up(
    make_client, monkeypatch
) -> None:
    client = apple_client(make_client)
    await sign_in(client, {"sub": "apple-1", "email": "r@example.com"})
    real = httpx.AsyncClient
    monkeypatch.setattr(
        apple.httpx,
        "AsyncClient",
        lambda **kwargs: real(
            transport=httpx.MockTransport(lambda request: httpx.Response(400)), **kwargs
        ),
    )
    assert (await client.delete("/api/account", headers=CSRF_HEADERS)).status_code == 204
    assert await users(client) == []
