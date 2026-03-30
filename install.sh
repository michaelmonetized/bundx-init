#!/usr/bin/env bash
set -euo pipefail

INSTALL_DIR="${HOME}/.local/bin"
BIN_PATH="${INSTALL_DIR}/bundx-init"
RAW_URL="${BUNDX_INIT_RAW_URL:-https://raw.githubusercontent.com/michaelmonetized/bundx-init/main/bin/bundx-init}"

mkdir -p "$INSTALL_DIR"
curl -fsSL "$RAW_URL" -o "$BIN_PATH"
chmod +x "$BIN_PATH"

cat <<EOF
bundx-init installed to:
  $BIN_PATH

If ~/.local/bin is not on your PATH, add this to your shell config:
  export PATH="\$HOME/.local/bin:\$PATH"

Usage:
  bundx-init ~/Projects/my-next-app
EOF
