#!/usr/bin/env bash
# Runs a command without showing its output: this repository's logs are public,
# and a build or test log holds source lines, diffs, paths and warnings.
#
#   quiet.sh LABEL [--summary KIND]... -- COMMAND [ARG]...
#
# Everything COMMAND writes goes to $RUNNER_TEMP/quiet-logs/<label>.log, which is
# never printed or uploaded (the runner is thrown away after the job), and so do
# the runner's command files (GITHUB_STEP_SUMMARY, GITHUB_OUTPUT, GITHUB_ENV,
# GITHUB_PATH, GITHUB_STATE) as COMMAND sees them. Printed:
# only the lines of the log that match, as a whole, one of the fixed summary
# formats asked for (KIND below; nothing else of the log is ever shown), then
# `LABEL: passed (Ns)` or `LABEL: FAILED (exit N, Ns)`. The exit status is
# COMMAND's.
#
# KIND: cargo   `test result: ok. 12 passed; 0 failed; ...`
#       vitest  `Test Files  3 passed (3)`, `Tests  120 passed (120)`
#       svelte  `svelte-check found 0 errors and 0 warnings`
#       tauri   no log line at all: fixed phase markers only (`phase: frontend built`,
#               `phase: rust compiling`, `phase: rust built`, `phase: bundling`), so a
#               failure says where it stopped without showing anything of the source.
set -uo pipefail

label="${1:?usage: quiet.sh LABEL [--summary KIND]... -- COMMAND [ARG]...}"
shift
patterns=()
phases=0
while [ $# -gt 0 ] && [ "$1" != -- ]; do
  case "$1" in
    --summary)
      case "${2:-}" in
        cargo) patterns+=('test result: (ok|FAILED)\. [0-9]+ passed; [0-9]+ failed; [0-9]+ ignored; [0-9]+ measured; [0-9]+ filtered out; finished in [0-9.]+s') ;;
        vitest) patterns+=(' *(Test Files|Tests) +([0-9]+ (passed|failed|skipped|todo)( \| )?)+ \([0-9]+\)') ;;
        tauri) phases=1 ;;
        svelte) patterns+=('svelte-check found [0-9]+ errors? and [0-9]+ warnings?( in [0-9]+ files?)?') ;;
        *) echo "quiet.sh: unknown summary kind ${2:-}" >&2; exit 2 ;;
      esac
      shift 2
      ;;
    *) echo "quiet.sh: unexpected argument before --" >&2; exit 2 ;;
  esac
done
[ "${1:-}" = -- ] || { echo "quiet.sh: missing -- COMMAND" >&2; exit 2; }
shift
[ $# -gt 0 ] || { echo "quiet.sh: missing COMMAND" >&2; exit 2; }

tmp="$RUNNER_TEMP"
if command -v cygpath >/dev/null 2>&1; then tmp="$(cygpath -u "$tmp")"; fi
dir="$tmp/quiet-logs"
mkdir -p "$dir"
log="$dir/$(printf '%s' "$label" | tr -c 'A-Za-z0-9._-' '_').log"

# The runner's command files are public too (the job summary above all): COMMAND
# gets private files instead, never read back.
sink="$RUNNER_TEMP/quiet-logs/runner-files"
start=$SECONDS
GITHUB_STEP_SUMMARY="$sink" GITHUB_OUTPUT="$sink" GITHUB_ENV="$sink" GITHUB_PATH="$sink" GITHUB_STATE="$sink" \
  "$@" > "$log" 2>&1 < /dev/null
status=$?
secs=$((SECONDS - start))

for pattern in ${patterns[@]+"${patterns[@]}"}; do
  # Colours stripped first; a line is shown only when the pattern matches all of it.
  sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g; s/\r$//' "$log" | grep -E -x -- "$pattern" | sed -E 's/^ +//' || true
done

if [ "$phases" -eq 1 ]; then
  clean="$(sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g; s/\r$//' "$log")"
  grep -qiE 'Running beforeBuildCommand' <<<"$clean" && echo "phase: frontend started"
  grep -qE 'built in [0-9.]+ ?m?s' <<<"$clean" && echo "phase: frontend built"
  grep -qiE 'resource path .* (does ?n.t exist|not found)' <<<"$clean" && echo "error class: missing resource"
  grep -qiE '(externalBin|sidecar|binaries/).*(does ?n.t exist|not found|no such file)' <<<"$clean" && echo "error class: missing sidecar"
  grep -qiE 'cargo metadata' <<<"$clean" && echo "error class: cargo metadata"
  grep -qiE 'rustup target add|target .* (is )?not installed' <<<"$clean" && echo "error class: rust target missing"
  grep -qiE 'npm (ERR|error)|command not found|is not recognized' <<<"$clean" && echo "error class: command or npm"
  grep -qiE 'failed to (parse|read|deserialize).*(config|json|toml)|unknown field|invalid type' <<<"$clean" && echo "error class: configuration"
  grep -qiE 'icon' <<<"$clean" && echo "error class: mentions icons"
  grep -qE '^ *Compiling overdesk ' <<<"$clean" && echo "phase: rust compiling"
  grep -qE '^ *Finished .*(release|profile)' <<<"$clean" && echo "phase: rust built"
  grep -qE '^ *Bundling ' <<<"$clean" && echo "phase: bundling"
fi

if [ "$status" -eq 0 ]; then
  echo "$label: passed (${secs}s)"
else
  echo "$label: FAILED (exit $status, ${secs}s)"
  echo "::error::$label failed (its output is kept private)"
fi
exit "$status"
