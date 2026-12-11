echo "MySQL init after Superset migrations..."

# Grant SELECT access to a subset of superset metadata tables
for TABLE in ab_user dashboards logs slices tables; do
    mysql -u {{ MYSQL_ROOT_USERNAME }} --password="{{ MYSQL_ROOT_PASSWORD }}" --host "{{ MYSQL_HOST }}" --port {{ MYSQL_PORT }} -e "GRANT SELECT ON {{ SUPERSET_DB_METADATA_NAME }}.${TABLE} TO '{{ SUPERSET_DB_USERNAME }}'@'%';"
done

{%- if ASPECTS_ENABLE_PLATFORM_REPLICATION %}
# Platform replication user: reads the binary log and copies only the
# replicated tables.
echo "Creating the platform replication user..."
mysql -u {{ MYSQL_ROOT_USERNAME }} --password="{{ MYSQL_ROOT_PASSWORD }}" --host "{{ MYSQL_HOST }}" --port {{ MYSQL_PORT }} -e "\
CREATE USER IF NOT EXISTS '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%' IDENTIFIED BY '{{ ASPECTS_MYSQL_REPLICATION_PASSWORD }}'; \
ALTER USER '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%' IDENTIFIED BY '{{ ASPECTS_MYSQL_REPLICATION_PASSWORD }}'; \
GRANT REPLICATION SLAVE, REPLICATION CLIENT ON *.* TO '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%'; \
GRANT SELECT ON {{ OPENEDX_MYSQL_DATABASE }}.student_courseenrollment TO '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%'; \
GRANT SELECT ON {{ OPENEDX_MYSQL_DATABASE }}.auth_user TO '{{ ASPECTS_MYSQL_REPLICATION_USERNAME }}'@'%';"
{% endif %}
