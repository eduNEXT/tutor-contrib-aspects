echo "MySQL init after Superset migrations..."

# Grant SELECT access to a subset of superset metadata tables
for TABLE in ab_user dashboards logs slices tables; do
    mysql -u {{ MYSQL_ROOT_USERNAME }} --password="{{ MYSQL_ROOT_PASSWORD }}" --host "{{ MYSQL_HOST }}" --port {{ MYSQL_PORT }} -e "GRANT SELECT ON {{ SUPERSET_DB_METADATA_NAME }}.${TABLE} TO '{{ SUPERSET_DB_USERNAME }}'@'%';"
done

{%- if ASPECTS_ENABLE_PLATFORM_REPLICATION %}
# Platform replication user: reads the binary log and snapshots only the
# replicated tables. Created here, after the Aspects migrations, so a connector
# that is already running cannot snapshot before the ClickHouse copies exist.
# A new account starts locked and is unlocked with its password only after the
# grants, so the connector never logs in without them (it would snapshot no
# tables and never snapshot again).
# The snapshot needs table-level SELECT (a column grant on auth_user is refused
# by SHOW commands), and the binary log carries whole rows anyway; the
# connector's column filter keeps every auth_user column but id and username
# out of ClickHouse.
echo "Creating the platform replication user..."
mysql -u {{ MYSQL_ROOT_USERNAME }} --password="{{ MYSQL_ROOT_PASSWORD }}" --host "{{ MYSQL_HOST }}" --port {{ MYSQL_PORT }} -e "\
CREATE USER IF NOT EXISTS '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%' ACCOUNT LOCK; \
GRANT REPLICATION SLAVE, REPLICATION CLIENT ON *.* TO '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%'; \
GRANT SELECT ON {{ OPENEDX_MYSQL_DATABASE }}.student_courseenrollment TO '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%'; \
GRANT SELECT ON {{ OPENEDX_MYSQL_DATABASE }}.auth_user TO '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%'; \
ALTER USER '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%' IDENTIFIED BY '{{ ASPECTS_MYSQL_REPLICATION_PASSWORD }}' ACCOUNT UNLOCK;"
{% endif %}
