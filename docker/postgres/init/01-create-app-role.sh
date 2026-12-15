#!/bin/bash
# Creates the role PayFlow connects as: it can log in and create its own
# databases, but it is not a superuser (least privilege, as with the native
# setup in Milestone 1 and the application user on RDS later).
#
# The Postgres image runs this once, on first start with an empty data
# directory. Changing it later has no effect until the volume is recreated.
set -euo pipefail

# The name and password are passed as psql variables, not pasted into the SQL
# by the shell, so quotes or other special characters can't break the statement.
psql -v ON_ERROR_STOP=1 \
  --username "$POSTGRES_USER" \
  --dbname "$POSTGRES_DB" \
  --set app_user="$APP_DB_USER" \
  --set app_password="$APP_DB_PASSWORD" <<'SQL'
CREATE ROLE :"app_user" WITH LOGIN CREATEDB PASSWORD :'app_password';
SQL
