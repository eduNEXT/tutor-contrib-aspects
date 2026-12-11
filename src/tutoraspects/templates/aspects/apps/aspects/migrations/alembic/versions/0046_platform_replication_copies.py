"""
create the platform replication copy tables.

Copies of the platform's MySQL tables that mysql_ch_replicator fills from the
binary log. They always exist; ASPECTS_ENABLE_PLATFORM_REPLICATION only turns the
replicator on. They are created here, with the exact structure the replicator
would create (every MySQL column in order plus _version), so that the dbt models
that read them can be built before the replicator first runs; the replicator
creates its tables with IF NOT EXISTS and inserts rows by position.

.. pii: Stores every column of the platform's auth_user, replicated from MySQL:
   username, email, names and password hashes. The replicator has no column filter.
.. pii_types: user_id, username, email_address, name, password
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
            INDEX _version _version TYPE minmax GRANULARITY 1,
            INDEX idx_id id TYPE bloom_filter GRANULARITY 1
        ) ENGINE {engine}(_version)
        PARTITION BY intDiv(id, 4294967)
        ORDER BY id;
        """
    )
    op.execute(
        f"""
        CREATE TABLE IF NOT EXISTS {{ ASPECTS_PLATFORM_DATABASE }}.auth_user
        {on_cluster}
        (
            id Int32,
            password String,
            last_login Nullable(DateTime64(6)),
            is_superuser Bool,
            username String,
            first_name String,
            last_name String,
            email String,
            is_staff Bool,
            is_active Bool,
            date_joined DateTime64(6),
            _version UInt64,
            INDEX _version _version TYPE minmax GRANULARITY 1,
            INDEX idx_id id TYPE bloom_filter GRANULARITY 1
        ) ENGINE {engine}(_version)
        PARTITION BY intDiv(id, 4294967)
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
