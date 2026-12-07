"""Apple refresh token client

`apple_refresh_client` names the Apple client a stored refresh token was issued to: NULL
for the Services ID (the web flow), the bundle ID for the iOS app's native sign-in.
Revocation at deletion names the same client (docs/auth.md § Sign in with Apple).

Revision ID: ab80ed761841
Revises: 91a706782e8d
Create Date: 2026-12-07 15:55:41.387035
"""

from __future__ import annotations

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "ab80ed761841"
down_revision: str | None = "91a706782e8d"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("users", sa.Column("apple_refresh_client", sa.String(length=255), nullable=True))


def downgrade() -> None:
    op.drop_column("users", "apple_refresh_client")
