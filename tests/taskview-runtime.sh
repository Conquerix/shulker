#!/usr/bin/env bash
set -euo pipefail
script="$1"
[ -f "$script" ] || {
	echo 'TaskView runtime migration script is missing'
	exit 1
}
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/state/postgres"
export EVENTS="$fixture/events"

cat >"$fixture/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >> "$EVENTS"
case "$1" in
  inspect)
    if [ "$MODE" = database ]; then
      echo unhealthy
    else
      echo healthy
    fi
    ;;
  rm)
    exit 0
    ;;
  run)
    [ "$MODE" != migration ]
    ;;
esac
STUB
cat >"$fixture/bin/validate" <<'STUB'
#!/usr/bin/env bash
echo validate >> "$EVENTS"
[ "$MODE" != state ]
STUB
cat >"$fixture/bin/backup" <<'STUB'
#!/usr/bin/env bash
echo backup >> "$EVENTS"
[ "$MODE" != backup ]
STUB
for stub in "$fixture/bin/"*; do
	sed "1s|.*|#!$(command -v bash)|" "$stub" >"$stub.fixed"
	mv "$stub.fixed" "$stub"
done
chmod +x "$fixture/bin/"*

export TASKVIEW_DB_WAIT_ATTEMPTS=2
export TASKVIEW_DB_WAIT_SLEEP=0
export PATH="$fixture/bin:$PATH"

for mode in state database backup migration success; do
	export MODE="$mode"
	: >"$EVENTS"
	touch "$fixture/state/postgres/PG_VERSION"
	if bash "$script" "$fixture/state" "$fixture/lock" validate backup "$fixture/bin/docker" "migration:test@sha256:0"; then
		[ "$mode" = success ] || {
			echo "unexpected success: $mode"
			exit 1
		}
		python3 - "$EVENTS" <<'PY'
import sys
s = open(sys.argv[1]).read()
assert s.index('validate') < s.index('docker inspect') < s.index('backup') < s.index('docker run --rm --name taskview-migration')
PY
	else
		[ "$mode" != success ] || exit 1
		if [ "$mode" != migration ] && grep -q 'docker run ' "$EVENTS"; then
			exit 1
		fi
		if [ "$mode" = database ] && grep -q '^backup$' "$EVENTS"; then
			exit 1
		fi
	fi
done
echo 'TaskView migration gate: failed state/database/backup/migration block downstream startup'
