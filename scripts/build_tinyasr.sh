#!/bin/bash
# Builds CTinyASR.xcframework, the static tinyasr library the app links, and
# archives the source it came from.
#
#   ./scripts/build_tinyasr.sh
#
# Only needed when TINYASR_COMMIT moves: the result is committed. Needs cargo
# (brew install rust).
#
# Output, in Packages/CTinyASR; commit both together:
#   CTinyASR.xcframework          what the app links
#   tinyasr-<commit>-source.zip   the source the GPL asks us to offer with it
set -euo pipefail

TINYASR_REPO="https://github.com/dkaraush/tinyasr.git"
TINYASR_COMMIT="39021c5372df3d311c9968583c60331e03ab097b"
export MACOSX_DEPLOYMENT_TARGET="14.0"

command -v cargo >/dev/null || { echo "cargo missing: brew install rust" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Packages/CTinyASR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "==> Fetching tinyasr ${TINYASR_COMMIT:0:7}"
SRC="$WORK/tinyasr"
git init -q "$SRC"
cd "$SRC"
git remote add origin "$TINYASR_REPO"
# The repository carries over a gigabyte of models; none of it is needed here.
git sparse-checkout set --no-cone '/*' '!/models/' '!/web/'
git fetch -q --depth 1 --filter=blob:none origin "$TINYASR_COMMIT"
git -c advice.detachedHead=false checkout -q FETCH_HEAD

echo "==> Building ($(rustc --version))"
# Without the remap, panic messages carry the build machine's paths.
RUSTFLAGS="--remap-path-prefix=$SRC=tinyasr" \
  cargo build --quiet --release --features c-api --target-dir "$WORK/target"
strip -S "$WORK/target/release/libtinyasr.a" 2>/dev/null

mkdir "$WORK/headers"
cp include/tinyasr.h include/tinylid.h "$WORK/headers/"
cat > "$WORK/headers/module.modulemap" <<'MODULEMAP'
module CTinyASR {
  header "tinyasr.h"
  header "tinylid.h"
  export *
}
MODULEMAP

echo "==> Packaging"
rm -rf "$OUT/CTinyASR.xcframework" "$OUT"/tinyasr-*-source.zip
xcodebuild -create-xcframework \
  -library "$WORK/target/release/libtinyasr.a" -headers "$WORK/headers" \
  -output "$OUT/CTinyASR.xcframework" >/dev/null
cp LICENSE "$OUT/CTinyASR.xcframework/LICENSE"
git ls-files -t | sed -n 's/^H //p' | zip -q -X "$OUT/tinyasr-${TINYASR_COMMIT:0:7}-source.zip" -@

echo "==> $OUT/CTinyASR.xcframework"
