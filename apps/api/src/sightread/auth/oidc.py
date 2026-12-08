"""Google OIDC client (docs/auth.md § 1).

Authorization Code + PKCE via Authlib. The transient `state`/`code_verifier`/`nonce` live
in a short-lived signed Starlette session cookie; the durable credential is the
server-side session row created after the callback.
"""

from __future__ import annotations

from authlib.integrations.starlette_client import OAuth
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from ..config import Settings
from ..db.models import User
from .apple import APPLE_METADATA_URL, account_to_join

GOOGLE_METADATA_URL = "https://accounts.google.com/.well-known/openid-configuration"
DEV_USER_EMAIL = "dev@localhost"
DEV_USER_SUB = "dev-local"

# Key in the transient signed cookie holding the request to resume after sign-in. Set by
# `/oauth/authorize` when a connector flow needs a web session first (docs/auth.md § 4).
POST_LOGIN_KEY = "post_login_path"
# The one-time token of the dev login's form on `/oauth/authorize`'s sign-in page.
DEV_LOGIN_FORM_KEY = "dev_login_form"

# The locale the visitor was reading the sign-in page in, parked across the Google round
# trip so the callback can return them to the same one. Google is the only leg that loses
# it: the locale otherwise lives in the URL (docs/auth.md § 1).
POST_LOGIN_LOCALE_KEY = "post_login_locale"


def build_oauth(settings: Settings) -> OAuth:
    oauth = OAuth()
    oauth.register(
        name="google",
        server_metadata_url=GOOGLE_METADATA_URL,
        client_id=settings.google_client_id,
        client_secret=settings.google_client_secret,
        client_kwargs={"scope": "openid email profile", "code_challenge_method": "S256"},
    )
    if settings.apple_signin_configured:
        # Apple documents no PKCE, posts its answer back (`form_post`, required with these
        # scopes) and takes a client secret made per request (docs/auth.md § Sign in with
        # Apple): `client_secret` is set before each exchange.
        oauth.register(
            name="apple",
            server_metadata_url=APPLE_METADATA_URL,
            client_id=settings.apple_client_id,
            client_kwargs={
                "scope": "name email",
                "token_endpoint_auth_method": "client_secret_post",
            },
            authorize_params={"response_mode": "form_post"},
        )
    return oauth


async def upsert_user(
    db: AsyncSession,
    google_sub: str,
    email: str,
    name: str | None,
    picture: str | None = None,
    verified: bool = False,
) -> User:
    """A Google account is found by its Google `sub`; a first Google sign-in with a verified
    address joins the one Apple account it matches (docs/auth.md § Sign in with Apple, *Which
    account*). Email is refreshed on each sign-in, and name and picture on each that carries
    them: an ID token from the app's native sign-in may not."""
    user = (
        await db.execute(select(User).where(User.google_sub == google_sub))
    ).scalar_one_or_none()
    if user is None and verified:
        user = await account_to_join(db, User.google_sub, email)
        if user is not None:
            user.google_sub = google_sub
    if user is None:
        user = User(google_sub=google_sub)
        db.add(user)
    user.email = email
    user.email_verified = verified
    user.name = name or user.name
    user.picture = picture or user.picture
    await db.flush()
    return user
