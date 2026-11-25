#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# setup-care-db.sh <postgres container>
#
# leviosa.care's demo (../leviosa.care, terraform/care.tf) on production's
# Postgres: its own role and database, as setup-shared-services.sh does for
# staging, and isolated both ways:
#   CREATE ROLE <care user> LOGIN (no superuser, createdb, createrole,
#   replication or bypassrls); CREATE DATABASE <care db> OWNER <care user>;
#   CONNECT revoked from PUBLIC on the care database (only its owner and the
#   superuser connect), and from the care role on every other database.
#
# Idempotent; prints "changed: ..." per change and ends with
# "setup-care-db: changed" or "setup-care-db: unchanged". Ansible's `care`
# role runs it with the values from Infisical on stdin:
#   PROD_DB_USER                       leviosa prod/db POSTGRES_USER (superuser)
#   CARE_DB_USER, CARE_DB_PASSWORD, CARE_DB_NAME
#                                      leviosa-care staging/db POSTGRES_*
# Passwords reach psql through its stdin script, never a command line.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

me=setup-care-db
die() {
	printf '%s: ERROR: %s\n' "$me" "$*" >&2
	exit 1
}

[ $# -eq 1 ] || die "usage: setup-care-db.sh <postgres container>"
postgres=$1

for var in PROD_DB_USER CARE_DB_USER CARE_DB_NAME; do
	[[ ${!var:-} =~ ^[a-z_][a-z0-9_]*$ ]] || die "$var must be a lowercase identifier (got '${!var:-}')"
done
[[ ${CARE_DB_PASSWORD:-} =~ ^[A-Za-z0-9]{16,}$ ]] || die "CARE_DB_PASSWORD must be at least 16 letters and digits"
[ "$CARE_DB_USER" != "$PROD_DB_USER" ] || die "the care role must not be production's"
case $CARE_DB_NAME in leviosa | leviosa_staging | postgres | template0 | template1)
	die "the care database must be its own (got $CARE_DB_NAME)" ;;
esac

set_password=yes
if printf '%s\n' "$CARE_DB_PASSWORD" | docker exec -i "$postgres" sh -c '
	IFS= read -r PGPASSWORD
	export PGPASSWORD
	exec psql -X -q -tA -h "$(hostname)" -U "$1" -d "$2" -c "SELECT 1"
' sh "$CARE_DB_USER" "$CARE_DB_NAME" >/dev/null 2>&1; then
	set_password=no
fi

out=$(docker exec -i "$postgres" psql -X -q -tA -v ON_ERROR_STOP=1 -U "$PROD_DB_USER" -d postgres <<SQL
\set VERBOSITY terse
\set SHOW_CONTEXT never
\set role '$CARE_DB_USER'
\set password '$CARE_DB_PASSWORD'
\set set_password '$set_password'
\set db '$CARE_DB_NAME'
SELECT format('CREATE ROLE %I', :'role'),
	format('SELECT %L', 'changed: created the Postgres role ' || :'role')
	WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'role') \gexec
SELECT format('ALTER ROLE %I WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS', :'role'),
	format('SELECT %L', 'changed: set the attributes of the Postgres role ' || :'role')
	FROM pg_roles WHERE rolname = :'role'
	AND NOT (rolcanlogin AND NOT (rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) \gexec
SELECT format('ALTER ROLE %I WITH PASSWORD %L', :'role', :'password'),
	format('SELECT %L', 'changed: set the password of the Postgres role ' || :'role')
	WHERE :'set_password' = 'yes' \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'role'),
	format('SELECT %L', 'changed: created the database ' || :'db')
	WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'db') \gexec
SELECT format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC', :'db'),
	format('SELECT %L', 'changed: revoked CONNECT on the database ' || :'db' || ' from PUBLIC')
	WHERE has_database_privilege('public', :'db', 'CONNECT') \gexec
SELECT format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC, %I', datname, :'role'),
	format('SELECT %L', 'changed: revoked CONNECT on the database ' || datname || ' from PUBLIC and ' || :'role')
	FROM pg_database WHERE datname <> :'db' AND datallowconn
	AND has_database_privilege(:'role', datname, 'CONNECT') ORDER BY datname \gexec
SQL
) || die "the Postgres setup failed"

changes=0
while IFS= read -r line; do
	[ -n "$line" ] || continue
	printf '%s: %s\n' "$me" "$line"
	changes=$((changes + 1))
done <<<"$out"
echo "$me: database $CARE_DB_NAME ready; $CARE_DB_USER can connect to no other database"
if [ "$changes" -gt 0 ]; then echo "$me: changed"; else echo "$me: unchanged"; fi
