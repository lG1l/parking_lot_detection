"""정지 장면 관리자 검수 박스 (D-459, D-460)"""

from alembic import op

revision = "0010"
down_revision = "0009"


def upgrade() -> None:
    op.execute("ALTER TABLE still_frames ADD COLUMN review_boxes jsonb NOT NULL DEFAULT '[]'")


def downgrade() -> None:
    op.execute("ALTER TABLE still_frames DROP COLUMN review_boxes")
