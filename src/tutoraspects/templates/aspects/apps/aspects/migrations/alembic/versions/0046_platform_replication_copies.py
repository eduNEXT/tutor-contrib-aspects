"""
create the platform replication copy tables.

Copies of the platform's MySQL tables that the platform replication connector
fills from the binary log. They always exist; ASPECTS_ENABLE_PLATFORM_REPLICATION
only turns the connector on. The connector's auto.create.tables is off, so the
tables carry the version and deleted columns it writes on updates and deletes.

.. pii: Stores the id and username of every platform user, replicated from MySQL auth_user;
   a retirement in the platform reaches it as the replicated username change.
.. pii_types: user_id, username
.. pii_retirement: local_api
"""

from alembic import op

revision = "0046"
down_revision = "0045"
branch_labels = None
depends_on = None
on_cluster = " ON CLUSTER '{{CLICKHOUSE_CLUSTER_NAME}}' " if "{{CLICKHOUSE_CLUSTER_NAME}}" else ""
engine = (
    "ReplicatedReplacingMergeTree"
    if "{{CLICKHOUSE_CLUSTER_NAME}}"
    else "ReplacingMergeTree"
)


def upgrade():
    op.execute(
        f"""
        CREATE TABLE IF NOT EXISTS {{ ASPECTS_PLATFORM_DATABASE }}.student_courseenrollment
        {on_cluster}
        (
            id Int32,
            course_id String,
            created Nullable(DateTime64(6)),
            is_active Bool,
            mode String,
            user_id Int32,
            _version UInt64,
            is_deleted UInt8
        ) ENGINE {engine}(_version, is_deleted)
        ORDER BY id;
        """
    )
    # Only id and username: the connector's column filter keeps every other
    # auth_user column, including password hashes, out of ClickHouse.
    op.execute(
        f"""
        CREATE TABLE IF NOT EXISTS {{ ASPECTS_PLATFORM_DATABASE }}.auth_user
        {on_cluster}
        (
            id Int32,
            username String,
            _version UInt64,
            is_deleted UInt8
        ) ENGINE {engine}(_version, is_deleted)
        ORDER BY id;
        """
    )


def downgrade():
    op.execute(
        f"""
        DROP TABLE IF EXISTS {{ ASPECTS_PLATFORM_DATABASE }}.auth_user
        {on_cluster};
        """
    )
    op.execute(
        f"""
        DROP TABLE IF EXISTS {{ ASPECTS_PLATFORM_DATABASE }}.student_courseenrollment
        {on_cluster};
        """
    )
