"""Sign in with Apple finds an account too

An account is found by its Google `sub`, its Apple `sub`, or both, so `google_sub` may be
empty and at least one of the two must be set. `apple_refresh_token` keeps Apple's refresh
token, encrypted, for revocation when the account is deleted (docs/auth.md § Sign in with
Apple). `email_verified` says whether the provider of the last sign-in verified the address:
only a verified address is joined by the other provider's first sign-in. Existing accounts
start unverified until their next sign-in.

Revision ID: 91a706782e8d
Revises: 697e710bbdda
Create Date: 2026-12-07 06:21:38.374182
"""

from __future__ import annotations

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "91a706782e8d"
down_revision: str | None = "697e710bbdda"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column("users", sa.Column("apple_sub", sa.String(255), nullable=True))
    op.add_column("users", sa.Column("apple_refresh_token", sa.Text(), nullable=True))
    op.add_column(
        "users",
        sa.Column("email_verified", sa.Boolean(), nullable=False, server_default=sa.false()),
    )
    op.create_unique_constraint("users_apple_sub_key", "users", ["apple_sub"])
    op.alter_column("users", "google_sub", existing_type=sa.String(255), nullable=True)
    op.create_check_constraint(
        "users_has_a_sign_in", "users", "google_sub IS NOT NULL OR apple_sub IS NOT NULL"
    )


def downgrade() -> None:
    # An account Apple alone finds has nothing to keep it by once `apple_sub` goes.
    op.execute("DELETE FROM users WHERE google_sub IS NULL")
    op.drop_constraint("users_has_a_sign_in", "users", type_="check")
    op.alter_column("users", "google_sub", existing_type=sa.String(255), nullable=False)
    op.drop_constraint("users_apple_sub_key", "users", type_="unique")
    op.drop_column("users", "email_verified")
    op.drop_column("users", "apple_refresh_token")
    op.drop_column("users", "apple_sub")
