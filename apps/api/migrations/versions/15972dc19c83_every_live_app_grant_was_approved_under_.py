"""Every live app grant was approved under the consent page it holds

A grant whose scope holds `chat` (the iOS app's, by its web flow or its native sign-in) was
approved when `chat` reached only the chat and a few account routes. It now opens nearly
every control-plane route, so it is revoked with its codes, access and refresh tokens, and
the app signs in again once, under the consent page that says so (docs/auth.md § 4, The
iOS app); no grant is widened without it. Data only: no table changes.

Revision ID: 15972dc19c83
Revises: 7afb4d714975
Create Date: 2026-12-10 15:59:53.711098
"""

from __future__ import annotations

from collections.abc import Sequence

from alembic import op

revision: str = "15972dc19c83"
down_revision: str | None = "7afb4d714975"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    # Codes, access and refresh rows alike: each carries its grant's scope.
    op.execute(
        "UPDATE oauth_grants SET revoked_at = now() "
        "WHERE revoked_at IS NULL AND ' ' || scope || ' ' LIKE '% chat %'"
    )


def downgrade() -> None:
    # A revoked grant stays revoked: its app signed in again meanwhile, or will.
    pass
