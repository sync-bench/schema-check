#!/usr/bin/env bash
# Runs each check named in CHECKS, shows its report in the log and the job summary with an
# annotation per finding, and exits with the worst check's code, so a finding fails the job.
# With CHECKS empty it runs lint and doctor, which need no setup, and the schema check too once a
# container is named. There, a repo with no Xcode project skips doctor with a warning, since a
# generated project may not be committed; doctor named outright fails the job instead.
set -uo pipefail

status=0
couldnt="::error title=sync-bench couldn't check::"

# Sets report and code to the check's output and exit code.
run() {
  report=$("$SYNC_BENCH" "$@" --format github 2>&1)
  code=$?
}

# Shows the report, whose annotations GitHub picks out of the log, and adds it to the summary.
summarize() {
  local title=$1
  printf '%s\n' "$report"
  {
    printf '## %s\n\n' "$title"
    printf '```text\n%s\n```\n\n' "$(grep -v '^::' <<<"$report")"
  } >>"$GITHUB_STEP_SUMMARY"
  ((code > status)) && status=$code
}

checks=${CHECKS:-}
auto=false
if [[ -z ${checks//[ ,]/} ]]; then
  auto=true
  checks=lint,doctor
  [[ -n ${CONTAINER:-} ]] && checks+=,schema
fi

for check in ${checks//,/ }; do
  case $check in
    lint)
      run lint "$APP_PATH"
      summarize "Lint: \`$APP_PATH\`"
      ;;
    doctor)
      run doctor "$APP_PATH"
      if $auto && ((code == 2)) && grep -q '\[doctor\.no-project\]' <<<"$report"; then
        message="Skipped doctor: there's no .xcodeproj in \`$APP_PATH\`. If the project is generated, as with XcodeGen or Tuist, generate it in a step before this one, or set path to its folder."
        echo "::warning title=sync-bench skipped a check::${message//\`/}"
        printf '## Doctor: `%s`\n\n%s\n\n' "$APP_PATH" "$message" >>"$GITHUB_STEP_SUMMARY"
        continue
      fi
      summarize "Doctor: \`$APP_PATH\`"
      ;;
    schema)
      missing=()
      [[ -z ${CONTAINER:-} ]] && missing+=(container)
      [[ -z ${TEAM:-} ]] && missing+=(team)
      [[ -z ${SYNC_BENCH_CKTOOL_TOKEN:-} ]] && missing+=(token)
      if ((${#missing[@]})); then
        printf -v list '%s, ' "${missing[@]}"
        echo "${couldnt}The schema check needs the container, team and token inputs, and this job has no ${list%, }. The token comes from a repository secret, which pull requests from forks don't get. Set them, or leave schema out of checks."
        status=2
        continue
      fi
      if [[ -n ${RUNNER_OS:-} && $RUNNER_OS != macOS ]]; then
        echo "${couldnt}The schema check runs on a macOS runner, because it reads the container through cktool, which ships with Xcode. Set runs-on: macos-latest, or run lint and doctor here and the schema check in a macOS job."
        status=2
        continue
      fi

      args=(schema check --container "$CONTAINER" --team "$TEAM")
      [[ -n ${APP:-} ]] && args+=(--app "$APP")
      [[ -n ${BUILD:-} ]] && args+=(--build "$BUILD")
      run "${args[@]}"
      summarize "Schema check: \`$CONTAINER\`"
      ;;
    *)
      echo "${couldnt}checks has '$check', which isn't a check. Use lint, doctor or schema, separated by commas, or leave it out to run lint and doctor, and schema once container is set."
      status=2
      ;;
  esac
done

exit "$status"
