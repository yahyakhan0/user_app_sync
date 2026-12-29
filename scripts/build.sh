#!/usr/bin/env sh
# Build a flashable Magisk / KernelSU / APatch module archive from module/.
set -eu

REPO_ROOT=$(cd "${0%/*}/.." && pwd)
MOD_DIR="$REPO_ROOT/module"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/dist}"

if [ ! -f "$MOD_DIR/module.prop" ]; then
  echo "ERROR: $MOD_DIR/module.prop not found." >&2
  exit 1
fi

prop_get() {
  sed -n "s/^$1=//p" "$MOD_DIR/module.prop" | head -n 1 | tr -d '\r'
}

MOD_ID=$(prop_get id)
MOD_VER=$(prop_get version)
MOD_VC=$(prop_get versionCode)

if [ -z "$MOD_ID" ] || [ -z "$MOD_VER" ] || [ -z "$MOD_VC" ]; then
  echo "ERROR: id, version, and versionCode must be set in module/module.prop." >&2
  exit 1
fi

mkdir -p "$OUT_DIR"
ZIP_NAME="${MOD_ID}-${MOD_VER}.zip"
ZIP_PATH="$OUT_DIR/$ZIP_NAME"
rm -f "$ZIP_PATH" "$ZIP_PATH.sha256"

# Package module/ contents at archive root with clean Unix permissions.
python3 - "$MOD_DIR" "$ZIP_PATH" <<'PYEOF'
import os
import sys
import zipfile

mod_dir, zip_path = sys.argv[1], sys.argv[2]
skip_names = {".DS_Store", "Thumbs.db"}

with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
    for root, dirs, files in os.walk(mod_dir):
        dirs.sort()
        files.sort()
        for fname in files:
            if fname in skip_names or fname.endswith(".swp"):
                continue
            full = os.path.join(root, fname)
            rel = os.path.relpath(full, mod_dir).replace(os.sep, "/")
            data = open(full, "rb").read()
            if rel.endswith((".sh", ".prop", ".html", ".css", ".js")):
                data = data.replace(b"\r\n", b"\n")
            zi = zipfile.ZipInfo(rel)
            zi.date_time = (2026, 1, 1, 0, 0, 0)
            zi.create_system = 3  # Unix
            zi.compress_type = zipfile.ZIP_DEFLATED
            mode = 0o755 if (rel.endswith(".sh") or rel.startswith("bin/")) else 0o644
            zi.external_attr = (0o100000 | mode) << 16
            zf.writestr(zi, data)
PYEOF

if command -v sha256sum >/dev/null 2>&1; then
  (cd "$OUT_DIR" && sha256sum "$ZIP_NAME" > "$ZIP_NAME.sha256")
  HASH=$(awk '{print $1}' "$ZIP_PATH.sha256")
  echo "Built: $ZIP_PATH (version=$MOD_VER versionCode=$MOD_VC sha256=$HASH)"
else
  echo "Built: $ZIP_PATH (version=$MOD_VER versionCode=$MOD_VC)"
fi
