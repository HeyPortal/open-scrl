#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
desktop_dir="$(cd "$script_dir/.." && pwd)"
arch="$(uname -m)"
tmp_dir="$(mktemp -d /tmp/open-scrl-updater-test.XXXXXX)"
trap 'rm -rf "$tmp_dir"' EXIT

bin="$tmp_dir/test-updater"

xcrun swiftc \
    -target "$arch-apple-macosx27.0" \
    -warnings-as-errors \
    "$desktop_dir/native/UpdaterCore.swift" \
    "$script_dir/test-updater.swift" \
    -o "$bin"

"$bin"
