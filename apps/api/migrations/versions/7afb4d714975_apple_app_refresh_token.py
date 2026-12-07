"""Apple app refresh token

`apple_app_refresh_token` keeps the Apple refresh token issued to the iOS app's bundle ID by
its native sign-in, apart from the web flow's, which is issued to the Services ID: one token
per client, each revoked at deletion (docs/auth.md § Sign in with Apple).

Revision ID: 7afb4d714975
Revises: 91a706782e8d
Create Date: 2026-12-07 16:20:28.977224
"""

from __future__ import annotations

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "7afb4d714975"
down_revision: str | None = "91a706782e8d"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("users", sa.Column("apple_app_refresh_token", sa.Text(), nullable=True))


def downgrade() -> None:
    op.drop_column("users", "apple_app_refresh_token")
