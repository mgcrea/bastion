#!/bin/bash
# Stage a synthetic LogPane in an isolated executable. Never launch Bastion.
set -euo pipefail
cd "$(dirname "$0")/.."
host=${1:?pass a Mac SSH alias}
case ${2:-} in
  ""|--store|--profile|--host|--native|--check-direct) ;;
  *) echo "Usage: $0 host [--store|--profile|--host|--native|--check-direct]" >&2; exit 2 ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/Sources"
if [ "${2:-}" = --store ]; then touch "$work/store-only"; fi
src=apps/apple/Bastion
cp "$src"/{CompactLog,LogAnchor}.swift scripts/log-burst.swift "$work/Sources/"
sed '/^\/\/\/ Post a log line/,$d' "$src/Log.swift" > "$work/Sources/Log.swift"
{ echo 'import SwiftUI'; sed -n '/^struct LogPane:/,/^struct Tally:/p' "$src/ActivityPanes.swift" | sed '$d'; } > "$work/Sources/Pane.swift"
mkdir "$work/swift-render-kit"
cp -R apps/apple/Packages/swift-render-kit/{Sources,Package.swift,Tests} "$work/swift-render-kit/"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.3
import PackageDescription
let package = Package(name: "Burst", platforms: [.macOS(.v26)],
  dependencies: [.package(path: "swift-render-kit")],
  targets: [.executableTarget(name: "Burst", dependencies: [
    .product(name: "RenderKitTable", package: "swift-render-kit")], path: "Sources")])
SWIFT
if [ "${2:-}" = --check-direct ]; then
  sed '/^@main/,$d' scripts/log-burst.swift > "$work/Sources/log-burst.swift"
  cp scripts/log-direct-check.swift "$work/Sources/"
  swift run --package-path "$work" -j 3 Burst
  exit 0
fi
if [ "${2:-}" = --profile ]; then python3 scripts/stage-log-profile.py "$work"; fi
if [ "${2:-}" = --host ]; then python3 scripts/stage-log-host.py "$work"; fi
if [ "${2:-}" = --native ]; then python3 scripts/stage-log-host.py "$work" --native; fi
mkdir /tmp/renderkit-eva.lock
trap 'rmdir /tmp/renderkit-eva.lock; rm -rf "$work"' EXIT
COPYFILE_DISABLE=1 tar -C "$work" -czf - . | ssh -oBatchMode=yes -- "$host" '
set -eu
mkdir /tmp/renderkit-eva.lock
trap "rmdir /tmp/renderkit-eva.lock" EXIT
dir=$(mktemp -d)
trap "rm -rf \"$dir\"; rmdir /tmp/renderkit-eva.lock" EXIT
cd "$dir"
tar -xzf -
swift build -c release -j 3
sleep 10
if [ -f store-only ]; then
  .build/release/Burst --store
  exit 0
fi
if [ -f host-trial ]; then
  set -- baseline incremental direct
  if [ -f native-trial ]; then set -- direct native; fi
  for mode in "$@"; do
    HOST_MODE=$mode BASTION_RENDER_LOG=1 .build/release/Burst > warmup || { cat warmup >&2; exit 1; }
  done
  set -- baseline incremental direct incremental direct baseline direct baseline incremental
  if [ -f native-trial ]; then set -- direct native native direct native direct direct native; fi
  for mode in "$@"; do
    HOST_MODE=$mode BASTION_RENDER_LOG=1 .build/release/Burst > sample || { cat sample >&2; exit 1; }
    if [ "$(grep -c "^BURST " sample)" != 1 ] || ! grep "^BURST host=$mode compact=true " sample >> measured; then
      cat sample >&2
      exit 1
    fi
  done
  echo MEASURED
  cat measured
  exit 0
fi
if [ -f profile ]; then
  BASTION_RENDER_LOG=1 .build/release/Burst > warmup || { cat warmup >&2; exit 1; }
  for pass in 1 2 3; do
    BASTION_RENDER_LOG=1 .build/release/Burst > sample || { cat sample >&2; exit 1; }
    if [ "$(grep -c "^BURST compact=true " sample)" != 1 ] || [ "$(grep -c "^FRAMES " sample)" != 1 ]; then
      cat sample >&2
      exit 1
    fi
    cat sample >> profiles
  done
  echo MEASURED
  cat profiles
  exit 0
fi
for mode in 0 1; do
  BASTION_RENDER_LOG=$mode .build/release/Burst > warmup || { cat warmup >&2; exit 1; }
  sed "s/^BURST /WARMUP /" warmup
done
for mode in 0 1 1 0 1 0 0 1; do
  BASTION_RENDER_LOG=$mode .build/release/Burst > sample || { cat sample >&2; exit 1; }
  expected=false
  if [ "$mode" = 1 ]; then expected=true; fi
  if [ "$(grep -c "^BURST " sample)" != 1 ] || ! grep "^BURST compact=$expected " sample >> measured; then
    echo "Invalid sample for mode $mode" >&2
    cat sample >&2
    exit 1
  fi
done
echo MEASURED
cat measured'
