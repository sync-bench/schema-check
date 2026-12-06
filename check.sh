#!/usr/bin/env bash
# Runs each check named in CHECKS, shows its report in the log and the job summary with an
# annotation per finding, and exits with the worst check's code, so a finding fails the job.
set -uo pipefail

status=0

run_check() {
  local title=$1
  shift

  local report code
  report=$("$SYNC_BENCH" "$@" --format github 2>&1)
  code=$?

  printf '%s\n' "$report"

  {
    printf '## %s\n\n' "$title"
    printf '```text\n%s\n```\n\n' "$(grep -v '^::' <<<"$report")"
  } >>"$GITHUB_STEP_SUMMARY"

  ((code > status)) && status=$code
}

for check in ${CHECKS//,/ }; do
  case $check in
    lint)
      run_check "Lint: \`$APP_PATH\`" lint "$APP_PATH"
      ;;
    doctor)
      run_check "Doctor: \`$APP_PATH\`" doctor "$APP_PATH"
      ;;
    schema)
      if [[ -z ${CONTAINER:-} || -z ${TEAM:-} ]]; then
        echo "::error title=sync-bench couldn't check::The schema check needs the container and team inputs, and a token. Set them, or leave schema out of checks."
        status=2
        continue
      fi

      args=(schema check --container "$CONTAINER" --team "$TEAM")
      [[ -n ${APP:-} ]] && args+=(--app "$APP")
      [[ -n ${BUILD:-} ]] && args+=(--build "$BUILD")
      run_check "Schema check: \`$CONTAINER\`" "${args[@]}"
      ;;
    *)
      echo "::error title=sync-bench couldn't check::checks has '$check', which isn't a check. Use lint, doctor or schema, separated by commas."
      status=2
      ;;
  esac
done

exit "$status"
