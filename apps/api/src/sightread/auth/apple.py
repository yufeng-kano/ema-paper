"""Sign in with Apple (docs/auth.md § Sign in with Apple).

Apple's web flow through Authlib, as Google's: the client secret is an ES256 JWT made for
each request, and the refresh token is kept AES-256-GCM encrypted so the account's tokens
can be revoked when it is deleted.
"""

from __future__ import annotations

import base64
import logging
import os
import time

import httpx
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from joserfc import jwt
from joserfc.errors import JoseError
from joserfc.jwk import ECKey
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from ..config import Settings
from ..db.models import User

logger = logging.getLogger(__name__)

APPLE_ISSUER = "https://appleid.apple.com"
APPLE_METADATA_URL = f"{APPLE_ISSUER}/.well-known/openid-configuration"
APPLE_REVOKE_URL = f"{APPLE_ISSUER}/auth/revoke"
APPLE_TOKEN_URL = f"{APPLE_ISSUER}/auth/token"
# A client secret lives this long; one is made for each request to Apple.
CLIENT_SECRET_SECONDS = 300
REVOKE_TIMEOUT_SECONDS = 10
# The nonce of the authorization in flight, in the transient signed cookie.
APPLE_NONCE_KEY = "apple_nonce"
# The HKDF `info` that makes the refresh-token key differ from every other use of
# SECRET_KEY.
_TOKEN_KEY_INFO = b"sightread apple refresh token v1"


def client_secret(settings: Settings, client_id: str | None = None) -> str:
    """The ES256 JWT Apple takes as `client_secret`, signed with the team's key, for the
    Services ID or, given one, another client of the team's (the app's bundle ID)."""
    key = ECKey.import_key(settings.apple_private_key.replace("\\n", "\n"))
    now = int(time.time())
    return jwt.encode(
        {"alg": "ES256", "kid": settings.apple_key_id},
        {
            "iss": settings.apple_team_id,
            "iat": now,
            "exp": now + CLIENT_SECRET_SECONDS,
            "aud": APPLE_ISSUER,
            "sub": client_id or settings.apple_client_id,
        },
        key,
    )


def _token_key(settings: Settings) -> bytes:
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=None, info=_TOKEN_KEY_INFO).derive(
        settings.secret_key.encode("utf-8")
    )


def encrypt_refresh_token(settings: Settings, token: str) -> str:
    nonce = os.urandom(12)
    sealed = AESGCM(_token_key(settings)).encrypt(nonce, token.encode("utf-8"), None)
    return base64.urlsafe_b64encode(nonce + sealed).decode("ascii")


def decrypt_refresh_token(settings: Settings, stored: str) -> str:
    raw = base64.urlsafe_b64decode(stored)
    return AESGCM(_token_key(settings)).decrypt(raw[:12], raw[12:], None).decode("utf-8")


async def upsert_apple_user(
    db: AsyncSession,
    claims: dict,
    refresh_token: str | None,
    settings: Settings,
    app_refresh_token: str | None = None,
) -> User:
    """The account an Apple ID token signs in to: found by its `sub`; on a first sign-in,
    the one account with no Apple `sub` whose address matches a verified, non-relay Apple
    address; otherwise a new account. The address and the refresh tokens are refreshed: the
    web flow's, issued to the Services ID, and the app's, issued to its bundle ID."""
    sub = claims["sub"]
    email = claims["email"]
    verified = claims_bool(claims, "email_verified")
    user = (await db.execute(select(User).where(User.apple_sub == sub))).scalar_one_or_none()
    if user is None and verified and not claims_bool(claims, "is_private_email"):
        user = await account_to_join(db, User.apple_sub, email)
        if user is not None:
            user.apple_sub = sub
    if user is None:
        user = User(apple_sub=sub, email=email)
        db.add(user)
    user.email = email
    user.email_verified = verified
    if refresh_token:
        user.apple_refresh_token = encrypt_refresh_token(settings, refresh_token)
    if app_refresh_token:
        user.apple_app_refresh_token = encrypt_refresh_token(settings, app_refresh_token)
    await db.flush()
    return user


async def account_to_join(db: AsyncSession, provider_sub, email: str) -> User | None:
    """The one account a first sign-in with a verified address joins (docs/auth.md § Sign
    in with Apple, *Which account*): no `sub` of this provider yet, the same address
    (trimmed, any letter case), verified by the provider that set it. None when there is
    no such account or more than one."""
    matches = list(
        (
            await db.execute(
                select(User)
                .where(provider_sub.is_(None))
                .where(User.email_verified.is_(True))
                .where(func.lower(func.trim(User.email)) == email.strip().lower())
                .limit(2)
            )
        ).scalars()
    )
    return matches[0] if len(matches) == 1 else None


def claims_bool(claims: dict, name: str) -> bool:
    """Apple writes its boolean claims as JSON booleans or as the strings "true"/"false"."""
    value = claims.get(name)
    return value is True or value == "true"


async def revoke(settings: Settings, user_id: int, stored: str, client: str | None = None) -> None:
    """Tell Apple a deleted account's tokens are void (docs/auth.md § Deleting the account),
    as the client the token was issued to, best effort: a failure is logged without the
    token."""
    client_id = client or settings.apple_client_id
    try:
        token = decrypt_refresh_token(settings, stored)
        async with httpx.AsyncClient(timeout=REVOKE_TIMEOUT_SECONDS) as client:
            response = await client.post(
                APPLE_REVOKE_URL,
                data={
                    "client_id": client_id,
                    "client_secret": client_secret(settings, client_id),
                    "token": token,
                    "token_type_hint": "refresh_token",
                },
            )
        if response.status_code != 200:
            logger.warning(
                "account %d: Apple refused the revocation (%d)", user_id, response.status_code
            )
    # The account is deleted either way. A key that will not load is a ValueError or a
    # JoseError.
    except (httpx.HTTPError, InvalidTag, ValueError, JoseError) as exc:
        logger.warning("account %d: Apple was not told: %s", user_id, type(exc).__name__)
