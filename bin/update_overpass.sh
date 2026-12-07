#!/bin/bash

set -eo pipefail

# TODO: split to two files - one with while loop for unattended use
# one for updating to current state - second called by first

DIFF_FILE=/db/diffs/changes.osc

OVERPASS_META=${OVERPASS_META:-no}
OVERPASS_COMPRESSION=${OVERPASS_COMPRESSION:-gz}
OVERPASS_FLUSH_SIZE=${OVERPASS_FLUSH_SIZE:-16}
OVERPASS_DIFF_PREPROCESS=${OVERPASS_DIFF_PREPROCESS:-}

if [ -z "$OVERPASS_DIFF_URL" ]; then
	echo "No OVERPASS_DIFF_URL set. Skipping update."
	exit 0
fi

# Prints the current sequence number of the replication server (empty if unavailable)
get_server_sequence() {
	/app/venv/bin/python - "${OVERPASS_DIFF_URL}" /db/cookie.jar <<'EOF'
import http.cookiejar
import sys

import osmium.replication.server as rserver

with rserver.ReplicationServer(sys.argv[1]) as svr:
    jar = http.cookiejar.MozillaCookieJar(sys.argv[2])
    jar.load(sys.argv[2])
    svr.set_request_parameter('cookies', jar)
    info = svr.get_state_info()
    print(info.sequence if info is not None else '')
EOF
}

(
	set -eo pipefail
	UPDATE_ARGS=("--flush-size=${OVERPASS_FLUSH_SIZE}")
	if [[ "${OVERPASS_META}" == "attic" ]]; then
		UPDATE_ARGS+=("--keep-attic")
	elif [[ "${OVERPASS_META}" == "yes" ]]; then
		UPDATE_ARGS+=("--meta")
	fi

	if [[ ! -d /db/diffs ]]; then
		mkdir -p /db/diffs
	fi

	if { /app/bin/dispatcher --show-dir || true; } | grep -q File_Error; then
		UPDATE_ARGS+=("--db-dir=/db/db")
	fi

	if [[ "${USE_OAUTH_COOKIE_CLIENT}" = "yes" ]]; then
		/app/venv/bin/python /app/bin/oauth_cookie_client.py -o /db/cookie.jar -s /secrets/oauth-settings.json --format netscape
		echo >>/db/cookie.jar
	fi

	# Initialize /db/replicate_id with the starting replication sequence number
	# before entering the diff-fetching loop:
	# - Runs when initial state arguments are passed (e.g. -O <planet-file> or
	#   -D <timestamp> during init) or when /db/replicate_id is missing/empty.
	# - If no arguments were passed (e.g. cron run when /db/replicate_id was
	#   lost or never created), falls back to the database's current timestamp
	#   in /db/db/osm_base_version (-D).
	# - Calling pyosmium-get-changes with -f /db/replicate_id and WITHOUT -o
	#   resolves and writes the sequence ID to /db/replicate_id (which requires
	#   the target file not to exist yet, hence rm -f) and exits 0 without
	#   downloading changes yet. This ensures /db/replicate_id is persisted even
	#   if the subsequent diff fetch returns exit code 3 (no new changes yet).
	if [[ $# -gt 0 || ! -s /db/replicate_id ]]; then
		if [[ $# -eq 0 && -s /db/db/osm_base_version ]]; then
			set -- -D "$(tr -d '\n\r ' </db/db/osm_base_version)"
		fi
		rm -f /db/replicate_id
		/app/venv/bin/pyosmium-get-changes -vvv "$@" --cookie /db/cookie.jar --server "${OVERPASS_DIFF_URL}" -f /db/replicate_id
	fi

	while true; do
		# if DIFF_FILE doesn't exit, try fetch new data
		if [[ ! -e ${DIFF_FILE} ]]; then
			cp -f /db/replicate_id /db/replicate_id.backup
			set +e
			/app/venv/bin/pyosmium-get-changes -vvv --cookie /db/cookie.jar --server "${OVERPASS_DIFF_URL}" -o "${DIFF_FILE}" -f /db/replicate_id
			OSMIUM_STATUS=$?
			set -e
			if [[ "${OSMIUM_STATUS}" -eq 3 ]]; then
				# pyosmium-get-changes exits with 3 both when there is nothing new
				# (logging a misleading "Error while downloading diffs.") and when
				# the state or diff download failed. Ask the server to tell them apart.
				rm -f "${DIFF_FILE}"
				LOCAL_SEQ=$(tr -d '\n\r ' </db/replicate_id)
				SERVER_SEQ=$(get_server_sequence || true)
				if [[ ! "${SERVER_SEQ}" =~ ^[0-9]+$ ]]; then
					echo "Could not download replication state from ${OVERPASS_DIFF_URL}. Will retry later."
				elif [[ "${LOCAL_SEQ}" =~ ^[0-9]+$ ]] && ((LOCAL_SEQ >= SERVER_SEQ)); then
					echo "Already up to date (sequence ${LOCAL_SEQ}, server at ${SERVER_SEQ}). The 'Error while downloading diffs' message above can be ignored."
				else
					echo "Failed to download diffs (local sequence ${LOCAL_SEQ}, server at ${SERVER_SEQ}). Will retry later."
				fi
				break
			elif [[ "${OSMIUM_STATUS}" -ne 0 ]]; then
				cp -f /db/replicate_id.backup /db/replicate_id
				rm -f "${DIFF_FILE}"
				echo "Failed to fetch changes with status code: ${OSMIUM_STATUS}"
				exit "${OSMIUM_STATUS}"
			fi
		else
			echo "${DIFF_FILE} exists. Trying to apply again."
		fi

		# if DIFF_FILE is non-empty, try to process it
		if [[ -s ${DIFF_FILE} ]]; then
			VERSION=$(osmium fileinfo -e -g data.timestamp.last "${DIFF_FILE}" || (cp -f /db/replicate_id.backup /db/replicate_id && echo "Broken file" && cat "${DIFF_FILE}" && rm -f "${DIFF_FILE}" && exit 1))
			if [[ -n "${VERSION// /}" ]]; then
				#Check if an Preprocessing command exists and try to execute it
				if [[ -n ${OVERPASS_DIFF_PREPROCESS:+x} ]]; then
					echo "Running preprocessing command: ${OVERPASS_DIFF_PREPROCESS}"
					eval "${OVERPASS_DIFF_PREPROCESS}"
				fi
				echo /app/bin/update_from_dir --osc-dir="$(dirname "${DIFF_FILE}")" --version="${VERSION}" "${UPDATE_ARGS[@]}"
				/app/bin/update_from_dir --osc-dir="$(dirname "${DIFF_FILE}")" --version="${VERSION}" "${UPDATE_ARGS[@]}"
			else
				echo "Empty version, skipping file"
				cat "${DIFF_FILE}"
			fi
		fi

		# processed successfuly, remove
		rm -f "${DIFF_FILE}"
		echo "There are still some updates remaining"
	done
) 2>&1 | tee -a /db/changes.log
