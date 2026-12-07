"""The iOS app's native sign-in (docs/auth.md § 4, Native sign-in), with Apple and Google
stubbed: their key sets and Apple's token endpoint answer from inside the process."""

from __future__ import annotations

import hashlib
import time
from urllib.parse import parse_qs

import httpx
import pytest
from httpx import AsyncClient
from joserfc import jwt
from joserfc.jwk import RSAKey
from pydantic import ValidationError
from sqlalchemy import select

from sightread.auth import apple, native
from sightread.auth.oauth_as import APP_GRANTED_SCOPE
from sightread.db.models import User
from sightread.routes.oauth import ID_TOKEN_TYPE, TOKEN_EXCHANGE

from .conftest import CSRF_HEADERS, base_settings
from .connector_helpers import register_client, token_request
from .helpers import bearer
from .test_apple_sign_in import APPLE

APP_REDIRECT_URI = "emapaper://oauth/callback"
BUNDLE_ID = "com.example.app"
GOOGLE_IOS_CLIENT_ID = "123-ios.apps.googleusercontent.com"
NATIVE = {
    **APPLE,
    "apple_bundle_id": BUNDLE_ID,
    "google_ios_client_id": GOOGLE_IOS_CLIENT_ID,
    "oauth_app_redirect_uri": APP_REDIRECT_URI,
}
NONCE = "raw-nonce-the-app-made"
HASHED_NONCE = hashlib.sha256(NONCE.encode()).hexdigest()
# `apple.httpx` and `native.httpx` are one module: patch from the real class, never from
# a patch already in place.
REAL_ASYNC_CLIENT = httpx.AsyncClient


class Provider:
    """One provider's signing key, its published key set, and what was sent to it."""

    def __init__(self, kid: str) -> None:
        self.key = RSAKey.generate_key(2048, parameters={"kid": kid})
        self.published = [self.key]
        self.sent: list[httpx.Request] = []
        # Apple's token endpoint: the refresh token, and an ID token naming the account.
        self.token_answer = httpx.Response(
            200,
            json={
                "refresh_token": "native-refresh",
                "id_token": self.id_token(sub="apple-native-1"),
            },
        )

    def id_token(self, **claims) -> str:
        return jwt.encode({"alg": "RS256", "kid": self.key.kid}, claims, self.key)


@pytest.fixture
def providers(monkeypatch) -> dict[str, Provider]:
    """Apple and Google, both answering every request the server makes to them."""
    stubs = {"apple": Provider("apple-kid"), "google": Provider("google-kid")}
    native._key_sets.clear()

    def answer(request: httpx.Request) -> httpx.Response:
        url = str(request.url)
        if url == native.APPLE_KEYS_URL:
            stubs["apple"].sent.append(request)
            return httpx.Response(
                200, json={"keys": [k.as_dict(private=False) for k in stubs["apple"].published]}
            )
        if url == native.GOOGLE_KEYS_URL:
            stubs["google"].sent.append(request)
            return httpx.Response(
                200, json={"keys": [k.as_dict(private=False) for k in stubs["google"].published]}
            )
        if url == apple.APPLE_TOKEN_URL:
            stubs["apple"].sent.append(request)
            return stubs["apple"].token_answer
        return httpx.Response(404)

    real = REAL_ASYNC_CLIENT
    monkeypatch.setattr(
        native.httpx,
        "AsyncClient",
        lambda **kwargs: real(transport=httpx.MockTransport(answer), **kwargs),
    )
    yield stubs
    native._key_sets.clear()


def apple_claims(**overrides) -> dict:
    now = int(time.time())
    return {
        "iss": apple.APPLE_ISSUER,
        "aud": BUNDLE_ID,
        "sub": "apple-native-1",
        "email": "reader@example.com",
        "email_verified": "true",
        "iat": now,
        "exp": now + 600,
        "nonce": HASHED_NONCE,
        **overrides,
    }


def google_claims(**overrides) -> dict:
    now = int(time.time())
    return {
        "iss": "https://accounts.google.com",
        "aud": GOOGLE_IOS_CLIENT_ID,
        "azp": GOOGLE_IOS_CLIENT_ID,
        "sub": "google-native-1",
        "email": "reader@example.com",
        "email_verified": True,
        "name": "A Reader",
        "picture": "https://lh3.googleusercontent.com/a/x",
        "iat": now,
        "exp": now + 3600,
        "nonce": HASHED_NONCE,
        **overrides,
    }


async def app_client_id(client: AsyncClient) -> str:
    registered = await register_client(client, APP_REDIRECT_URI)
    assert registered.status_code == 201, registered.text
    return registered.json()["client_id"]


async def exchange(client: AsyncClient, client_id: str, provider: str, token: str, **extra):
    return await token_request(
        client,
        grant_type=TOKEN_EXCHANGE,
        client_id=client_id,
        subject_token=token,
        subject_token_type=ID_TOKEN_TYPE,
        provider=provider,
        nonce=NONCE,
        **extra,
    )


async def users(client: AsyncClient) -> list[User]:
    async with client.app.state.sessionmaker() as db:
        return list((await db.execute(select(User).order_by(User.id))).scalars())


async def test_apple_signs_in_with_no_page_and_keeps_the_refresh_token(
    make_client, providers
) -> None:
    client = make_client(**NATIVE)
    client_id = await app_client_id(client)
    answer = await exchange(
        client,
        client_id,
        "apple",
        providers["apple"].id_token(**apple_claims()),
        authorization_code="the-code",
    )
    assert answer.status_code == 200, answer.text
    tokens = answer.json()
    assert tokens["scope"] == APP_GRANTED_SCOPE
    assert answer.headers["cache-control"] == "no-store"

    client.cookies.clear()
    me = await client.get("/api/me", headers={**bearer(tokens["access_token"]), **CSRF_HEADERS})
    assert me.status_code == 200
    assert me.json()["user"]["email"] == "reader@example.com"

    [user] = await users(client)
    assert user.apple_sub == "apple-native-1"
    assert user.email_verified is True
    # Kept apart from the web flow's token, which is issued to another client.
    assert user.apple_refresh_token is None
    assert apple.decrypt_refresh_token(base_settings(**NATIVE), user.apple_app_refresh_token) == (
        "native-refresh"
    )

    # The code was redeemed as the bundle ID, its client secret saying so.
    [redeemed] = [r for r in providers["apple"].sent if str(r.url) == apple.APPLE_TOKEN_URL]
    form = parse_qs(redeemed.content.decode())
    assert form["client_id"] == [BUNDLE_ID]
    assert form["code"] == ["the-code"]
    secret = jwt.decode(form["client_secret"][0], apple_public_key())
    assert secret.claims["sub"] == BUNDLE_ID


def apple_public_key():
    from joserfc.jwk import ECKey

    return ECKey.import_key(APPLE["apple_private_key"].replace("\\n", "\n"))


async def test_google_signs_in_with_its_name_and_picture(make_client, providers) -> None:
    client = make_client(**NATIVE, owner_emails="reader@example.com")
    client_id = await app_client_id(client)
    answer = await exchange(
        client, client_id, "google", providers["google"].id_token(**google_claims())
    )
    assert answer.status_code == 200, answer.text
    assert answer.json()["scope"] == APP_GRANTED_SCOPE

    [user] = await users(client)
    assert user.google_sub == "google-native-1"
    assert user.name == "A Reader"
    assert user.picture == "https://lh3.googleusercontent.com/a/x"
    # A verified OWNER_EMAILS address joins the owner group, as on the web.
    me = await client.get(
        "/api/me", headers={**bearer(answer.json()["access_token"]), **CSRF_HEADERS}
    )
    assert me.json()["console"] is True

    # A token without the profile claims leaves the name and picture as they were.
    bare = {k: v for k, v in google_claims().items() if k not in ("name", "picture")}
    again = await exchange(client, client_id, "google", providers["google"].id_token(**bare))
    assert again.status_code == 200
    [user] = await users(client)
    assert (user.name, user.picture) == ("A Reader", "https://lh3.googleusercontent.com/a/x")


async def test_the_second_provider_joins_the_first_account_on_a_verified_address(
    make_client, providers
) -> None:
    client = make_client(**NATIVE)
    client_id = await app_client_id(client)
    google = await exchange(
        client, client_id, "google", providers["google"].id_token(**google_claims())
    )
    assert google.status_code == 200
    apple_answer = await exchange(
        client, client_id, "apple", providers["apple"].id_token(**apple_claims())
    )
    assert apple_answer.status_code == 200
    [user] = await users(client)
    assert (user.google_sub, user.apple_sub) == ("google-native-1", "apple-native-1")


@pytest.mark.parametrize(
    ("provider", "claims"),
    [
        ("apple", apple_claims(aud="com.example.other")),
        ("apple", apple_claims(aud="com.example.signin")),  # the Services ID is the web's
        ("apple", apple_claims(iss="https://accounts.google.com")),
        ("apple", apple_claims(nonce=NONCE)),  # the raw nonce, not its hash
        # Past the clock leeway.
        ("apple", apple_claims(exp=int(time.time()) - native.CLOCK_LEEWAY_SECONDS - 10)),
        ("apple", {k: v for k, v in apple_claims().items() if k != "nonce"}),
        ("apple", {k: v for k, v in apple_claims().items() if k != "email"}),
        ("google", google_claims(aud="123-web.apps.googleusercontent.com")),
        ("google", google_claims(iss="https://evil.example.com")),
    ],
)
async def test_a_token_that_fails_a_check_is_refused_and_makes_no_account(
    make_client, providers, provider: str, claims: dict
) -> None:
    client = make_client(**NATIVE)
    client_id = await app_client_id(client)
    answer = await exchange(client, client_id, provider, providers[provider].id_token(**claims))
    assert answer.status_code == 400
    assert answer.json()["error"] == "invalid_grant"
    assert await users(client) == []


async def test_a_token_signed_by_another_key_is_refused(make_client, providers) -> None:
    client = make_client(**NATIVE)
    client_id = await app_client_id(client)
    forged = Provider("apple-kid").id_token(**apple_claims())
    answer = await exchange(client, client_id, "apple", forged)
    assert answer.json()["error"] == "invalid_grant"
    # A Google token presented as Apple's is refused too.
    google_token = providers["google"].id_token(**google_claims())
    assert (await exchange(client, client_id, "apple", google_token)).json()[
        "error"
    ] == "invalid_grant"


async def test_a_code_apple_refuses_refuses_the_sign_in(make_client, providers) -> None:
    client = make_client(**NATIVE)
    client_id = await app_client_id(client)
    providers["apple"].token_answer = httpx.Response(400, json={"error": "invalid_grant"})
    answer = await exchange(
        client,
        client_id,
        "apple",
        providers["apple"].id_token(**apple_claims()),
        authorization_code="spent",
    )
    assert answer.json()["error"] == "invalid_grant"
    assert await users(client) == []


async def test_a_code_issued_to_another_apple_account_is_refused(make_client, providers) -> None:
    client = make_client(**NATIVE)
    client_id = await app_client_id(client)
    providers["apple"].token_answer = httpx.Response(
        200,
        json={
            "refresh_token": "someone-elses",
            "id_token": providers["apple"].id_token(sub="apple-someone-else"),
        },
    )
    answer = await exchange(
        client,
        client_id,
        "apple",
        providers["apple"].id_token(**apple_claims()),
        authorization_code="their-code",
    )
    assert answer.json()["error"] == "invalid_grant"
    assert await users(client) == []


async def test_a_token_issued_a_little_ahead_of_this_clock_is_taken(make_client, providers) -> None:
    client = make_client(**NATIVE)
    client_id = await app_client_id(client)
    ahead = providers["apple"].id_token(**apple_claims(iat=int(time.time()) + 30))
    assert (await exchange(client, client_id, "apple", ahead)).status_code == 200


def key_fetches(provider: Provider) -> int:
    return sum(1 for r in provider.sent if str(r.url) == native.APPLE_KEYS_URL)


async def test_a_rotated_key_is_fetched_again_at_most_once_a_minute(make_client, providers) -> None:
    client = make_client(**NATIVE)
    client_id = await app_client_id(client)
    first = providers["apple"].id_token(**apple_claims())
    assert (await exchange(client, client_id, "apple", first)).status_code == 200

    rotated = Provider("apple-kid-2")
    providers["apple"].key = rotated.key
    providers["apple"].published = [rotated.key]
    second = providers["apple"].id_token(**apple_claims())
    # Within the minute, an unknown key id sends for nothing: made-up ids cost nothing.
    assert (await exchange(client, client_id, "apple", second)).json()["error"] == "invalid_grant"
    assert key_fetches(providers["apple"]) == 1

    fetched_at, keys = native._key_sets[native.APPLE_KEYS_URL]
    native._key_sets[native.APPLE_KEYS_URL] = (fetched_at - native.KEYS_REFETCH_SECONDS, keys)
    assert (await exchange(client, client_id, "apple", second)).status_code == 200
    assert key_fetches(providers["apple"]) == 2
    # A bad signature under a known key id sends for nothing either.
    forged = Provider("apple-kid-2").id_token(**apple_claims())
    assert (await exchange(client, client_id, "apple", forged)).json()["error"] == "invalid_grant"
    assert key_fetches(providers["apple"]) == 2


async def test_only_the_app_signs_in_natively(make_client, providers) -> None:
    client = make_client(**NATIVE)
    token = providers["apple"].id_token(**apple_claims())
    connector = (await register_client(client, "https://claude.ai/api/callback")).json()
    refused = await exchange(client, connector["client_id"], "apple", token)
    assert refused.status_code == 400
    assert refused.json()["error"] == "unauthorized_client"
    unknown = await exchange(client, "no-such-client", "apple", token)
    assert unknown.status_code == 401

    # Emptying OAUTH_APP_REDIRECT_URI turns it off for the app's client too.
    client_id = await app_client_id(client)
    off = make_client(**{**NATIVE, "oauth_app_redirect_uri": ""})
    assert (await exchange(off, client_id, "apple", token)).json()["error"] == (
        "unauthorized_client"
    )


async def test_an_unconfigured_provider_or_a_missing_field_is_an_invalid_request(
    make_client, providers
) -> None:
    client = make_client(**{**NATIVE, "google_ios_client_id": "", "apple_bundle_id": ""})
    client_id = await app_client_id(client)
    for provider in ("apple", "google", "github"):
        token = providers.get(provider, providers["apple"]).id_token(**apple_claims())
        answer = await exchange(client, client_id, provider, token)
        assert answer.json()["error"] == "invalid_request", provider

    configured = make_client(**NATIVE)
    client_id = await app_client_id(configured)
    missing_nonce = await token_request(
        configured,
        grant_type=TOKEN_EXCHANGE,
        client_id=client_id,
        subject_token=providers["apple"].id_token(**apple_claims()),
        subject_token_type=ID_TOKEN_TYPE,
        provider="apple",
    )
    assert missing_nonce.json()["error"] == "invalid_request"


async def test_deleting_the_account_revokes_each_token_as_its_own_client(
    make_client, providers, monkeypatch
) -> None:
    client = make_client(**NATIVE)
    client_id = await app_client_id(client)
    tokens = (
        await exchange(
            client,
            client_id,
            "apple",
            providers["apple"].id_token(**apple_claims()),
            authorization_code="the-code",
        )
    ).json()
    # The same account signed in on the web too, and holds that flow's token.
    async with client.app.state.sessionmaker() as db:
        user = (await db.execute(select(User))).scalar_one()
        user.apple_refresh_token = apple.encrypt_refresh_token(
            base_settings(**NATIVE), "web-refresh"
        )
        await db.commit()
    sent: list[httpx.Request] = []

    def answer(request: httpx.Request) -> httpx.Response:
        sent.append(request)
        return httpx.Response(200)

    real = REAL_ASYNC_CLIENT
    monkeypatch.setattr(
        apple.httpx,
        "AsyncClient",
        lambda **kwargs: real(transport=httpx.MockTransport(answer), **kwargs),
    )
    client.cookies.clear()
    deleted = await client.delete(
        "/api/account", headers={**bearer(tokens["access_token"]), **CSRF_HEADERS}
    )
    assert deleted.status_code == 204
    revoked = {}
    for request in sent:
        form = parse_qs(request.content.decode())
        secret = jwt.decode(form["client_secret"][0], apple_public_key())
        assert secret.claims["sub"] == form["client_id"][0]
        revoked[form["client_id"][0]] = form["token"][0]
    assert revoked == {APPLE["apple_client_id"]: "web-refresh", BUNDLE_ID: "native-refresh"}


def test_the_bundle_id_needs_sign_in_with_apple() -> None:
    with pytest.raises(ValidationError, match="APPLE_BUNDLE_ID"):
        base_settings(apple_bundle_id=BUNDLE_ID)
