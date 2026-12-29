#!/usr/bin/env sh
# Download official SQLite amalgamation and build static Android sqlite3 binaries
# into module/bin/<abi>/sqlite3 for arm64-v8a and armeabi-v7a.
set -eu

REPO_ROOT=$(cd "${0%/*}/.." && pwd)
OUT_BASE="${OUT_BASE:-$REPO_ROOT/module/bin}"
SQLITE_VER="3550000"
SQLITE_YEAR="2026"
SQLITE_URL="https://www.sqlite.org/${SQLITE_YEAR}/sqlite-amalgamation-${SQLITE_VER}.zip"
SQLITE_SHA3="d1ae05ff834bde94ce8d795034d3727ea12fae09711b96703539ba580b824214"
API_LEVEL="${ANDROID_API_LEVEL:-21}"

find_ndk() {
  for d in \
    "${ANDROID_NDK_HOME:-}" \
    "${ANDROID_NDK_LATEST_HOME:-}" \
    "${ANDROID_NDK_ROOT:-}" \
    /usr/local/lib/android/sdk/ndk/* \
    "${ANDROID_HOME:-/opt/android-sdk}"/ndk/*; do
    if [ -n "$d" ] && [ -d "$d/toolchains/llvm/prebuilt/linux-x86_64/bin" ]; then
      echo "$d"
      return 0
    fi
  done
  return 1
}

NDK_DIR=$(find_ndk) || {
  echo "ERROR: Android NDK not found. Set ANDROID_NDK_HOME." >&2
  exit 1
}
TOOLCHAIN="$NDK_DIR/toolchains/llvm/prebuilt/linux-x86_64/bin"
STRIP="$TOOLCHAIN/llvm-strip"
echo "Using Android NDK: $NDK_DIR (API $API_LEVEL)"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

ZIP="$TMP_DIR/sqlite-amalgamation-${SQLITE_VER}.zip"
echo "Downloading $SQLITE_URL ..."
curl -fsSL "$SQLITE_URL" -o "$ZIP"

python3 - "$ZIP" "$SQLITE_SHA3" <<'PYEOF'
import hashlib, sys
path, expect = sys.argv[1], sys.argv[2].lower()
h = hashlib.sha3_256()
with open(path, "rb") as f:
    for chunk in iter(lambda: f.read(65536), b""):
        h.update(chunk)
got = h.hexdigest()
if got != expect:
    sys.stderr.write(f"ERROR: SHA3-256 mismatch: expected {expect}, got {got}\n")
    sys.exit(1)
print(f"Verified SHA3-256: {got}")
PYEOF

python3 - "$ZIP" "$TMP_DIR/src" <<'PYEOF'
import os, sys, zipfile
zip_path, out_dir = sys.argv[1], sys.argv[2]
os.makedirs(out_dir, exist_ok=True)
with zipfile.ZipFile(zip_path) as zf:
    zf.extractall(out_dir)
PYEOF

SRC_DIR="$TMP_DIR/src/sqlite-amalgamation-${SQLITE_VER}"
if [ ! -f "$SRC_DIR/sqlite3.c" ] || [ ! -f "$SRC_DIR/shell.c" ]; then
  echo "ERROR: Expected sqlite3.c and shell.c in $SRC_DIR" >&2
  exit 1
fi

CFLAGS="-Os -pipe -static \
  -DSQLITE_THREADSAFE=0 \
  -DSQLITE_OMIT_LOAD_EXTENSION \
  -DSQLITE_ENABLE_FTS3 \
  -DSQLITE_ENABLE_FTS3_PARENTHESIS \
  -DSQLITE_ENABLE_FTS4 \
  -DSQLITE_ENABLE_FTS5 \
  -DSQLITE_ENABLE_RTREE \
  -DSQLITE_ENABLE_JSON1 \
  -DSQLITE_ENABLE_COLUMN_METADATA \
  -DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1"
LDFLAGS="-Wl,-z,max-page-size=16384 -lm"

build_abi() {
  ABI="$1"
  CC="$TOOLCHAIN/$2"
  if [ ! -x "$CC" ]; then
    echo "ERROR: Compiler not found: $CC" >&2
    exit 1
  fi
  DEST_DIR="$OUT_BASE/$ABI"
  mkdir -p "$DEST_DIR"
  OUT_BIN="$DEST_DIR/sqlite3"
  echo "Building $ABI -> $OUT_BIN ..."
  # shellcheck disable=SC2086
  "$CC" $CFLAGS "$SRC_DIR/shell.c" "$SRC_DIR/sqlite3.c" -o "$OUT_BIN" $LDFLAGS
  if [ -x "$STRIP" ]; then
    "$STRIP" --strip-all "$OUT_BIN"
  fi
  chmod 0755 "$OUT_BIN"
  ls -lh "$OUT_BIN"
  if command -v file >/dev/null 2>&1; then
    file "$OUT_BIN"
  fi
}

build_abi "arm64-v8a" "aarch64-linux-android${API_LEVEL}-clang"
build_abi "armeabi-v7a" "armv7a-linux-androideabi${API_LEVEL}-clang"
echo "Done building static Android sqlite3 binaries."
