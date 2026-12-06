#!/usr/bin/env bash
# Runs each check named in CHECKS and exits with the worst check's code, so a finding fails the job.
# With CHECKS empty it runs lint and doctor, which need no setup, and the schema check too once a
# container is named. There, a repo with no Xcode project skips doctor with a warning, since a
# generated project may not be committed; doctor named outright fails the job instead.
#
# The log shows each check under a heading with its result, then one line saying what failed. The
# annotations that mark each finding on the pull request come last, folded, since GitHub also
# prints each one in the log and the report above already says the same thing. The job summary
# gets a table of results and each check's report.
set -uo pipefail

status=0
bold=$'\e[1m' red=$'\e[31m' green=$'\e[32m' yellow=$'\e[33m' dim=$'\e[2m' reset=$'\e[0m'

# One entry per check, in order: its name for a sentence, its heading, its result, its report for
# the log, and the markdown the CLI wrote for the job summary.
names=() headings=() results=() states=() reports=() markdowns=()
markdown=""
# Every workflow command for the pull request, printed together at the end.
annotations=""

# The words for a count: "1 error", "2 notes".
count() {
  local n=$1 noun=$2
  ((n == 1)) && echo "1 $noun" || echo "$n ${noun}s"
}

# Records a check and prints its heading and report. state is passed, failed, couldnt or skipped.
record() {
  local name=$1 heading=$2 state=$3 result=$4 text=$5
  names+=("$name") headings+=("$heading") states+=("$state") results+=("$result") reports+=("$text")
  markdowns+=("$markdown")
  markdown=""

  local mark colour
  case $state in
    passed) mark="✓" colour=$green
      [[ $result != "nothing to fix" ]] && colour=$yellow ;;
    failed | couldnt) mark="✕" colour=$red ;;
    *) mark="–" colour=$dim ;;
  esac
  printf '\n%s%s%s  %s%s %s%s\n' "$bold" "$heading" "$reset" "$colour" "$mark" "$result" "$reset"
  [[ -n $text ]] && printf '%s\n' "$text"
}

# A check that couldn't start, with the annotation that says why on the pull request.
couldnt() {
  local name=$1 heading=$2 message=$3
  annotations+="::error title=sync-bench couldn't run the ${name}::${message}"$'\n'
  record "$name" "$heading" couldnt "couldn't run" "$message"
  status=2
}

# Runs the CLI, setting output, code, and the job summary markdown it wrote, which is empty when it
# couldn't run.
capture() {
  local file
  file=$(mktemp)
  output=$(GITHUB_STEP_SUMMARY=$file "$SYNC_BENCH" "$@" --format github 2>&1)
  code=$?
  markdown=$(<"$file")
  rm -f "$file"
}

# Records what capture got, split into the report and its annotations.
report() {
  local name=$1 heading=$2
  local text commands
  text=$(grep -v '^::' <<<"$output")
  commands=$(grep '^::' <<<"$output")
  [[ -n $commands ]] && annotations+="$commands"$'\n'

  local errors notes
  errors=$(grep -c '^::error ' <<<"$commands")
  notes=$(grep -c '^::notice ' <<<"$commands")

  local state result
  if ((code == 0)); then
    state=passed
    if ((notes)); then result=$(count "$notes" note); else result="nothing to fix"; fi
  elif ((code == 1)); then
    state=failed
    result=$(count "$errors" error)
    ((notes)) && result+=", $(count "$notes" note)"
  else
    state=couldnt result="couldn't run"
  fi

  record "$name" "$heading" "$state" "$result" "$text"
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
      capture lint "$APP_PATH"
      report lint "Lint · $APP_PATH"
      ;;
    doctor)
      heading="Doctor · $APP_PATH"
      capture doctor "$APP_PATH"
      if $auto && ((code == 2)) && grep -q '\[doctor\.no-project\]' <<<"$output"; then
        message="There's no .xcodeproj in $APP_PATH. If XcodeGen or Tuist generates the project, generate it in a step before this one, or set path to its folder."
        annotations+="::warning title=sync-bench skipped doctor::${message}"$'\n'
        record doctor "$heading" skipped "skipped" "$message"
        continue
      fi
      report doctor "$heading"
      ;;
    schema)
      heading="Schema check · ${CONTAINER:-no container}"
      missing=()
      [[ -z ${CONTAINER:-} ]] && missing+=(container)
      [[ -z ${TEAM:-} ]] && missing+=(team)
      [[ -z ${SYNC_BENCH_CKTOOL_TOKEN:-} ]] && missing+=(token)
      if ((${#missing[@]})); then
        printf -v list '%s, ' "${missing[@]}"
        couldnt "schema check" "$heading" "The schema check needs the container, team and token inputs, and this job has no ${list%, }. The token comes from a repository secret, which pull requests from forks don't get. Set them, or leave schema out of checks."
        continue
      fi
      if [[ -n ${RUNNER_OS:-} && $RUNNER_OS != macOS ]]; then
        couldnt "schema check" "$heading" "The schema check runs on a macOS runner, because it reads the container through cktool, which ships with Xcode. Set runs-on: macos-latest, or run lint and doctor here and the schema check in a macOS job."
        continue
      fi

      args=(schema check --container "$CONTAINER" --team "$TEAM")
      [[ -n ${APP:-} ]] && args+=(--app "$APP")
      [[ -n ${BUILD:-} ]] && args+=(--build "$BUILD")
      capture "${args[@]}"
      report "schema check" "$heading"
      ;;
    *)
      couldnt "$check" "$check" "checks has '$check', which isn't a check. Use lint, doctor or schema, separated by commas, or leave it out to run lint and doctor, and schema once container is set."
      ;;
  esac
done

# "doctor", "doctor and lint", "doctor, lint and the schema check".
sentence_list() {
  local items=("$@") n=$#
  if ((n == 1)); then
    echo "${items[0]}"
  else
    local head
    printf -v head '%s, ' "${items[@]:0:n-1}"
    echo "${head%, } and ${items[n - 1]}"
  fi
}

ran=0 bad=() total_notes=0
for i in "${!names[@]}"; do
  [[ ${states[i]} == skipped ]] && continue
  ((ran += 1))
  name=${names[i]}
  [[ $name == "schema check" ]] && name="the schema check"
  case ${states[i]} in
    failed) bad+=("$name (${results[i]%%, *})") ;;
    couldnt) bad+=("$name (couldn't run)") ;;
  esac
done
total_notes=$(grep -c '^::notice ' <<<"$annotations")

notes_line=""
((total_notes)) && notes_line=" $(count "$total_notes" note), which fail$( ((total_notes == 1)) && echo "s") nothing."

if ((${#bad[@]})); then
  verdict="${#bad[@]} of $(count "$ran" check) failed: $(sentence_list "${bad[@]}")."
  printf '\n%s%s✕ %s%s%s\n' "$bold" "$red" "$verdict" "$reset" "$notes_line"
else
  verdict="$(count "$ran" check), nothing to fix."
  ((ran == 1)) && verdict="1 check, nothing to fix."
  printf '\n%s%s✓ %s%s%s\n' "$bold" "$green" "$verdict" "$reset" "$notes_line"
fi

if [[ -n $annotations ]]; then
  printf '%sEach finding is also marked on the pull request, and the job summary has the full report.%s\n' "$dim" "$reset"
  echo "::group::Annotations for the pull request"
  printf '%s' "$annotations"
  echo "::endgroup::"
fi

# The job summary: a table of results, then each check's findings as the CLI wrote them, which
# escapes text from the app's files. Text the CLI didn't write as markdown is escaped here, so a
# file name can't add markdown or HTML to the page either way.
html() {
  local text=${1//&/&amp;}
  text=${text//</&lt;}
  text=${text//>/&gt;}
  text=${text//|/&#124;}
  printf '%s' "$text"
}

if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
  {
    printf '### sync-bench: %s\n\n' "$(html "$verdict")"
    printf '| Check | Result |\n| --- | --- |\n'
    for i in "${!names[@]}"; do
      case ${states[i]} in
        passed) icon="✅" ;;
        failed | couldnt) icon="❌" ;;
        *) icon="➖" ;;
      esac
      printf '| %s | %s %s |\n' "$(html "${headings[i]}")" "$icon" "$(html "${results[i]}")"
    done
    for i in "${!names[@]}"; do
      if [[ -n ${markdowns[i]} ]]; then
        printf '\n#### %s\n\n%s\n' "$(html "${headings[i]}")" "${markdowns[i]}"
      elif [[ -n ${reports[i]} ]]; then
        printf '\n#### %s\n\n<pre>%s</pre>\n' "$(html "${headings[i]}")" "$(html "${reports[i]}")"
      fi
    done
  } >>"$GITHUB_STEP_SUMMARY"
fi

exit "$status"
