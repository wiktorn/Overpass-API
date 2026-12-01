#!/usr/bin/env sh

OVERPASS_UPDATE_SLEEP=${OVERPASS_UPDATE_SLEEP:-60}

# Wait for the dispatcher, otherwise update_overpass.sh falls back to standalone mode (--db-dir)
wait_for_dispatcher() {
	while { /app/bin/dispatcher --show-dir 2>&1 || true; } | grep -q File_Error; do
		echo "Waiting for the dispatcher before running update..."
		sleep 2
	done
}

set +e
while true; do
	if [ -n "$OVERPASS_DIFF_URL" ]; then
		wait_for_dispatcher
		/app/bin/update_overpass.sh
	fi
	sleep "${OVERPASS_UPDATE_SLEEP}"
done
