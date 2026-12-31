#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h:h}"
check_dir="$(mktemp -d "${TMPDIR:-/tmp}/betterrecorder-media-check.XXXXXX")"
trap 'rm -rf "$check_dir"' EXIT
export BETTERRECORDER_CHECK_DIR="$check_dir"

swiftc -swift-version 5 \
    "$project_dir/Sources/BetterRecorder/CaptureWriter.swift" \
    "$project_dir/Sources/BetterRecorder/RecorderModel.swift" \
    "$project_dir/Support/tests/StreamChecks.swift" \
    "$project_dir/Support/tests/main.swift" \
    -o "$check_dir/media-check"
"$check_dir/media-check"
forced_status=0
"$check_dir/media-check" --force-exit || forced_status=$?
[[ "$forced_status" -eq 137 ]]
"$check_dir/media-check" --verify-forced-exit
swiftc -swift-version 5 "$project_dir/Sources/BetterRecorder/CaptureWriter.swift" "$project_dir/Support/tests/EdgeChecks.swift" -o "$check_dir/edge-check"
"$check_dir/edge-check"
