#!/usr/bin/env bash
# Runs one Dive task from a shell, streams its progress, and exits with its result:
# 0 when the model finished with an answer, 1 otherwise (step limit, abort, error).
#
# The app is launched through `open`, so macOS applies Dive's own permissions; started
# directly from a terminal, macOS would check the terminal's permissions instead.
# Any running Dive quits first, so a take shows a single menu-bar icon.
#
# Usage: scripts/run_task.sh --task "Turn on Dark Mode."
# DIVE_* environment variables are passed on to the app.
# Press Esc to abort the task.

set -o errexit
set -o nounset
set -o pipefail
if [[ "${TRACE-0}" == "1" ]]; then set -o xtrace; fi

if [[ "${1-}" =~ ^-*h(elp)?$ || $# -eq 0 ]]; then
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
fi

cd "$(dirname "$0")/.."

app="build/Dive.app"
if [[ ! -d "${app}" ]]; then
    echo "Build the app first: scripts/build_app.sh" >&2
    exit 2
fi

work="$(mktemp -d)"
touch "${work}/output.txt"
tail -n +1 -f "${work}/output.txt" &
tail_pid=$!
# shellcheck disable=SC2329  # invoked by the EXIT trap
cleanup() {
    kill "${tail_pid}" 2>/dev/null || true
    wait "${tail_pid}" 2>/dev/null || true  # reap it, so bash prints no "Terminated" notice
    rm -rf "${work}"
}
trap cleanup EXIT

# `open` doesn't pass the environment on, so forward Dive's own variables (DIVE_MODEL, ...) explicitly.
env_args=()
while IFS= read -r line; do
    env_args+=(--env "${line}")
done < <(env | grep '^DIVE_' || true)

open -W -n ${env_args[@]+"${env_args[@]}"} --stdout "${work}/output.txt" --stderr "${work}/output.txt" "${app}" \
    --args "$@" --exit-on-done --exit-code-file "${work}/exit-code"

sleep 0.3  # let tail print the last lines
exit "$(cat "${work}/exit-code" 2>/dev/null || echo 1)"
