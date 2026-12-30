#!/usr/bin/env bash
set -euo pipefail

# Verifies:
# 1. All `book/*.md` chapters, relative links, diagrams, and companion `book/app/` anchors resolve.
# 2. The book's companion Flix application (`book/app/`) compiles and passes its
#    dual-mode (Pure + SQLite WAL), schema-drift, outbox, and ContractFuzz suite
#    against the local Weft package.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WEFT_VER="$(python3 -c 'import pathlib, re; m = re.search(r"^\s*version\s*=\s*\"([^\"]+)\"", (pathlib.Path("'"$ROOT_DIR"'") / "flix.toml").read_text(), re.M); print(m.group(1))')"

echo "=== 1/2 Verifying book Markdown links & companion anchors ==="
python3 "$ROOT_DIR/tools/build-book.py" --check

if [ ! -f "$ROOT_DIR/artifact/package.fpkg" ] || [ ! -f "$ROOT_DIR/artifact/flix.toml" ]; then
    echo "Building local Weft package (${WEFT_VER}) via flix build-pkg..."
    (cd "$ROOT_DIR" && flix build-pkg)
fi

PKG_DEST="$ROOT_DIR/book/app/lib/github/dpraburaj/weft/$WEFT_VER"
mkdir -p "$PKG_DEST"
rm -f "$ROOT_DIR/book/app/packages.lock"
cp "$ROOT_DIR/artifact/package.fpkg" "$PKG_DEST/weft-${WEFT_VER}.fpkg"
cp "$ROOT_DIR/artifact/flix.toml" "$PKG_DEST/weft-${WEFT_VER}.toml"

if [ -d "$ROOT_DIR/lib/cache" ] && [ ! -d "$ROOT_DIR/book/app/lib/cache" ]; then
    cp -R "$ROOT_DIR/lib/cache" "$ROOT_DIR/book/app/lib/cache"
fi

echo "=== 2/2 Running dual-mode E2E & ContractFuzz tests on book/app ==="
(cd "$ROOT_DIR/book/app" && flix test)

echo "Book verification passed!"
