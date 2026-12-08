"""The iOS app's native sign-in (docs/auth.md § 4, Native sign-in).

The app signs in with Apple's system sheet or Google's own sign-in page and hands over the
provider's ID token. It is verified here against the provider's published keys, never
trusted on its word: signature, issuer, audience, expiry and the nonce the app made.
"""

from __future__ import annotations

import base64
import hashlib
import json
import time

import httpx
from joserfc import jwt
from joserfc.errors import InvalidKeyIdError, JoseError
from joserfc.jwk import KeySet

from ..config import Settings
from .apple import APPLE_ISSUER, APPLE_TOKEN_URL, client_secret

APPLE_KEYS_URL = f"{APPLE_ISSUER}/auth/keys"
GOOGLE_KEYS_URL = "https://www.googleapis.com/oauth2/v3/certs"
GOOGLE_ISSUERS = ["https://accounts.google.com", "accounts.google.com"]
# Both providers sign their ID tokens with RS256.
ID_TOKEN_ALGORITHMS = ["RS256"]
KEYS_TTL_SECONDS = 3600
# A key the cached set lacks sends for the set again at most this often, so tokens with
# made-up key ids cannot make the server ask the provider on every request.
KEYS_REFETCH_SECONDS = 60
# Clock drift between the provider and this server that `iat` and `exp` tolerate.
CLOCK_LEEWAY_SECONDS = 60
HTTP_TIMEOUT_SECONDS = 10

# url -> (fetched at, on the monotonic clock; the key set)
_key_sets: dict[str, tuple[float, KeySet]] = {}


class NativeSignInError(Exception):
    """Any failure of a native sign-in. Answered `invalid_grant` with no detail."""


async def _fetch_key_set(url: str) -> KeySet:
    async with httpx.AsyncClient(timeout=HTTP_TIMEOUT_SECONDS) as client:
        response = await client.get(url)
        response.raise_for_status()
    keys = KeySet.import_key_set(response.json())
    _key_sets[url] = (time.monotonic(), keys)
    return keys


async def verify_id_token(
    token: str, *, keys_url: str, issuers: list[str], audience: str, nonce: str
) -> dict:
    """The claims of a provider's ID token, once every check passes.

    The token's `nonce` must be the SHA-256 (hex) of the raw nonce the app sent: the app
    hands the provider the hash and keeps the raw value for this request. A key the cached
    set does not hold sends for the set again, at most once a minute, since providers
    rotate their keys.
    """
    try:
        cached = _key_sets.get(keys_url)
        age = time.monotonic() - cached[0] if cached else None
        keys = (
            await _fetch_key_set(keys_url) if age is None or age >= KEYS_TTL_SECONDS else cached[1]
        )
        try:
            decoded = jwt.decode(token, keys, algorithms=ID_TOKEN_ALGORITHMS)
        except InvalidKeyIdError:
            if age is None or age < KEYS_REFETCH_SECONDS:
                raise
            decoded = jwt.decode(
                token, await _fetch_key_set(keys_url), algorithms=ID_TOKEN_ALGORITHMS
            )
        claims = decoded.claims
        jwt.JWTClaimsRegistry(
            leeway=CLOCK_LEEWAY_SECONDS,
            iss={"essential": True, "values": issuers},
            aud={"essential": True, "value": audience},
            exp={"essential": True},
            nonce={"essential": True, "value": hashlib.sha256(nonce.encode()).hexdigest()},
        ).validate(claims)
    except (JoseError, ValueError, httpx.HTTPError) as exc:
        raise NativeSignInError from exc
    if not claims.get("sub") or not claims.get("email"):
        raise NativeSignInError
    return claims


async def redeem_apple_code(settings: Settings, code: str, sub: str) -> str | None:
    """The refresh token of an authorization code from the app's system sheet, redeemed as
    the bundle ID. Apple refusing the code refuses the sign-in, and so does a code issued to
    an Apple account other than `sub`, the one the ID token signed in."""
    try:
        async with httpx.AsyncClient(timeout=HTTP_TIMEOUT_SECONDS) as client:
            response = await client.post(
                APPLE_TOKEN_URL,
                data={
                    "client_id": settings.apple_bundle_id,
                    "client_secret": client_secret(settings, settings.apple_bundle_id),
                    "code": code,
                    "grant_type": "authorization_code",
                },
            )
        if response.status_code != 200:
            raise NativeSignInError
        answer = response.json()
        # Straight from Apple over TLS: its claims are read without checking the signature.
        payload = answer["id_token"].split(".")[1]
        issued_to = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    except (httpx.HTTPError, ValueError, KeyError, IndexError, AttributeError, JoseError) as exc:
        raise NativeSignInError from exc
    if issued_to.get("sub") != sub:
        raise NativeSignInError
    return answer.get("refresh_token")
