"""The console's dependencies (docs/admin.md § Signing in).

`require_console_session` guards the whole `/api/admin` router: the browser session and
nothing else. `require_permission` guards each route after it — and after the CSRF
header a mutation declares — so the refusals come in the documented order: a foreign
credential or no session (401), no `X-Requested-With` (403 `auth`), the permission
missing (403 `permission_denied`).
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Annotated

from fastapi import Depends, Request

from ..auth.deps import DbSession
from ..auth.sessions import SESSION_COOKIE, resolve_session
from ..db.models import User
from ..errors import ApiError
from .groups import permissions_of
from .permissions import ALL_PERMISSIONS


@dataclass
class Operator:
    """Who is using the console: the account, what its groups give it (in
    `ALL_PERMISSIONS` order, read on every request) and the request's client address,
    which the audit log records."""

    user: User
    permissions: tuple[str, ...]
    ip: str | None

    def can(self, permission: str) -> bool:
        """Whether the operator's groups give `permission`: what a route asks before it
        puts a field of another area into its payload."""
        return permission in self.permissions


async def require_console_session(request: Request, db: DbSession) -> Operator:
    # An API key, an OAuth access token or an upload ticket arrives as `Authorization`;
    # refusing on the header's presence keeps a script holding a browser's cookie too
    # out of the console (docs/auth.md § 1).
    if "authorization" in request.headers:
        raise ApiError(401, "auth", "The console takes a browser session only")
    token = request.cookies.get(SESSION_COOKIE)
    user = await resolve_session(db, token) if token else None
    if user is None:
        raise ApiError(401, "auth", "Not signed in")
    return Operator(
        user=user,
        permissions=await permissions_of(db, user.id),
        ip=request.client.host if request.client else None,
    )


ConsoleSession = Annotated[Operator, Depends(require_console_session)]


def require_permission(permission: str):
    """A route's one permission check."""
    if permission not in ALL_PERMISSIONS:
        raise ValueError(f"Unknown permission: {permission}")

    async def dependency(operator: ConsoleSession) -> Operator:
        if not operator.can(permission):
            raise ApiError(403, "permission_denied", f"This needs the {permission} permission")
        return operator

    return dependency
