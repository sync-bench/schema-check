#!/usr/bin/env bash
# Puts sync-bench on the runner's PATH for the checks and any later step. The published Action
# downloads the release its cli-version file names and runs it only if it matches the checksum
# publishing wrote beside it. This repo's own copy has neither file, so it builds the workspace's CLI.
set -euo pipefail

action=$(cd "$(dirname "$0")" && pwd)
couldnt="::error title=sync-bench couldn't install::"

if [[ ! -f $action/cli-version ]]; then
  cargo build --release --locked --quiet --bin sync-bench \
    --manifest-path "$action/../../Cargo.toml" --target-dir "$RUNNER_TEMP/sync-bench-target"
  bin=$RUNNER_TEMP/sync-bench-target/release
else
  version=$(<"$action/cli-version")
  case $RUNNER_OS-$RUNNER_ARCH in
    macOS-*) platform=macos-universal ;;
    Linux-X64) platform=linux-x86_64 ;;
    Linux-ARM64) platform=linux-arm64 ;;
    *)
      echo "${couldnt}There's no sync-bench build for $RUNNER_OS on $RUNNER_ARCH. Run the job on macos-latest, or on ubuntu-latest or ubuntu-24.04-arm for lint and doctor."
      exit 2
      ;;
  esac

  bin=$RUNNER_TEMP/sync-bench
  tarball=sync-bench-v$version-$platform.tar.gz
  # The release check points this at the binaries it's about to publish.
  url=${SYNC_BENCH_RELEASE_URL:-https://github.com/sync-bench/sync-bench/releases/download/v$version}
  mkdir -p "$bin"

  if ! curl --fail --silent --show-error --location --retry 3 \
    --output "$bin/$tarball" "$url/$tarball"; then
    echo "${couldnt}Couldn't download $tarball from $url. Re-run the job: GitHub's downloads sometimes fail for a moment."
    exit 2
  fi

  if ! (cd "$bin" && grep " $tarball\$" "$action/checksums" | shasum -a 256 --check --status); then
    echo "${couldnt}The downloaded $tarball doesn't match the checksum published with this Action, so it wasn't run. Re-run the job, and if it fails again, open an issue at https://github.com/sync-bench/sync-bench/issues."
    exit 2
  fi

  # The whole tarball, since GNU tar on Linux won't match `sync-bench` to its `./sync-bench`.
  tar -xzf "$bin/$tarball" -C "$bin"
  rm "$bin/$tarball"
fi

echo "$bin" >>"$GITHUB_PATH"
echo "SYNC_BENCH=$bin/sync-bench" >>"$GITHUB_ENV"
"$bin/sync-bench" --version
