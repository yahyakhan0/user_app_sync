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

# Force native ELF .tdata alignment >= 64 (arm64-v8a) / >= 32 (armeabi-v7a) so
# static Bionic executables satisfy PT_TLS alignment & skew checks even when
# Clang defaults to -femulated-tls at API < 29.
TLS_ALIGN_C="$TMP_DIR/tls_align.c"
cat > "$TLS_ALIGN_C" <<'CEOF'
#if defined(__aarch64__)
__asm__(
  ".section .tdata,\"awT\",@progbits\n"
  ".p2align 6\n"
  ".globl uas_bionic_tls_align\n"
  "uas_bionic_tls_align:\n"
  ".byte 1\n"
  ".zero 63\n"
  ".text\n"
);
#elif defined(__arm__)
__asm__(
  ".section .tdata,\"awT\",%progbits\n"
  ".p2align 5\n"
  ".globl uas_bionic_tls_align\n"
  "uas_bionic_tls_align:\n"
  ".byte 1\n"
  ".zero 31\n"
  ".text\n"
);
#endif
CEOF

verify_elf_tls() {
  _bin="$1"
  _abi="$2"
  python3 - "$_bin" "$_abi" <<'PYEOF'
import struct, sys

path, abi = sys.argv[1], sys.argv[2]
min_align = {"arm64-v8a": 64, "armeabi-v7a": 32}.get(abi, 0)
data = open(path, "rb").read()
assert data[:4] == b"\x7fELF", f"{path} is not an ELF binary"
ei_class = data[4]
ei_data = data[5]
endian = "<" if ei_data == 1 else ">"
PT_TLS = 7
tls = []
if ei_class == 2:
    e_phoff = struct.unpack_from(endian + "Q", data, 32)[0]
    e_phentsize, e_phnum = struct.unpack_from(endian + "HH", data, 54)
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type, p_flags, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_align = struct.unpack_from(
            endian + "IIQQQQQQ", data, off
        )
        if p_type == PT_TLS:
            tls.append((p_vaddr, p_filesz, p_memsz, p_align))
elif ei_class == 1:
    e_phoff = struct.unpack_from(endian + "I", data, 28)[0]
    e_phentsize, e_phnum = struct.unpack_from(endian + "HH", data, 42)
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_flags, p_align = struct.unpack_from(
            endian + "IIIIIIII", data, off
        )
        if p_type == PT_TLS:
            tls.append((p_vaddr, p_filesz, p_memsz, p_align))
else:
    raise SystemExit(f"Unsupported ELF class {ei_class} in {path}")

for p_vaddr, p_filesz, p_memsz, p_align in tls:
    skew = p_vaddr % p_align if p_align else -1
    if p_align < min_align:
        raise SystemExit(
            f"ERROR: {path} ({abi}) PT_TLS p_align={p_align} < {min_align} (vaddr={hex(p_vaddr)})"
        )
    if skew != 0 or (min_align and p_vaddr % min_align != 0):
        raise SystemExit(
            f"ERROR: {path} ({abi}) PT_TLS skew={skew} vaddr={hex(p_vaddr)} p_align={p_align}"
        )
    print(f"Verified {abi} PT_TLS: p_align={p_align} (min {min_align}), skew=0, vaddr={hex(p_vaddr)}, filesz={p_filesz}, memsz={p_memsz}")
if not tls:
    print(f"Verified {abi}: no PT_TLS segment present")
PYEOF
}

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
  "$CC" $CFLAGS "$TLS_ALIGN_C" "$SRC_DIR/shell.c" "$SRC_DIR/sqlite3.c" -o "$OUT_BIN" $LDFLAGS
  if [ -x "$STRIP" ]; then
    "$STRIP" --strip-all "$OUT_BIN"
  fi
  chmod 0755 "$OUT_BIN"
  verify_elf_tls "$OUT_BIN" "$ABI"
  ls -lh "$OUT_BIN"
  if command -v file >/dev/null 2>&1; then
    file "$OUT_BIN"
  fi
}

build_abi "arm64-v8a" "aarch64-linux-android${API_LEVEL}-clang"
build_abi "armeabi-v7a" "armv7a-linux-androideabi${API_LEVEL}-clang"
echo "Done building static Android sqlite3 binaries."
