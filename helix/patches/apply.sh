#!/usr/bin/env bash
# Re-apply local fixes to forge-installed cogs. Run after `forge pkg install` updates them.
#   steel-pty.patch:
#     - src/lib.rs: close the pty slave so terminals see EOF and close when their program exits
#     - term.scm:   split docked terminals that are on screen together (side by side at the
#                   bottom, stacked on the right), remove exited shell terminals, fix the crash on transparent themes,
#                   and export what sidekick.scm needs
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
data="${XDG_DATA_HOME:-$HOME/.local/share}/steel"

cd "$data/cogs/steel-pty"
if git apply --check -R "$here/steel-pty.patch" 2>/dev/null; then
  echo "steel-pty: already patched"
  exit 0
fi

git apply "$here/steel-pty.patch"
echo "steel-pty: patched, rebuilding the native library..."

target="${CARGO_TARGET_DIR:-$PWD/target}"
cargo build --release
cp "$target/release/libsteel_pty.so" "$data/native/libsteel_pty.so"
echo "steel-pty: installed $data/native/libsteel_pty.so"
