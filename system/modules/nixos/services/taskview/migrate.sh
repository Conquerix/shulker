#!/usr/bin/env bash
# Serialize TaskView pre-migration backups and schema migrations under one lock.
set -euo pipefail
state_dir="$1"
lock_file="$2"
validate="$3"
backup="$4"
docker_bin="$5"
migration_image="$6"

exec 9>"$lock_file"
flock -w 900 9

"$validate"

wait_attempts="${TASKVIEW_DB_WAIT_ATTEMPTS:-90}"
wait_sleep="${TASKVIEW_DB_WAIT_SLEEP:-2}"
db_healthy=0
for ((attempt = 0; attempt < wait_attempts; attempt++)); do
	if [ "$("$docker_bin" inspect --format '{{.State.Health.Status}}' taskview-database 2>/dev/null || true)" = "healthy" ]; then
		db_healthy=1
		break
	fi
	if [ "$wait_sleep" -gt 0 ] 2>/dev/null; then
		sleep "$wait_sleep"
	fi
done
if [ "$db_healthy" -ne 1 ]; then
	echo "TaskView PostgreSQL database did not become healthy" >&2
	exit 1
fi

# Every established startup takes a fresh portable backup before schema changes.
if [ -f "$state_dir/postgres/PG_VERSION" ]; then
	TASKVIEW_MAINTENANCE_LOCK_HELD=1 "$backup"
fi

"$docker_bin" rm -f taskview-migration >/dev/null 2>&1 || true
"$docker_bin" run --rm \
	--name taskview-migration \
	--network name=taskview_private,alias=migration \
	--env-file /run/taskview/migration.env \
	-e DB_HOST=database \
	-e DB_PORT=5432 \
	-e DB_NAME=taskview \
	-e DB_USER=taskview \
	"$migration_image"
