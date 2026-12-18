#!/usr/bin/env bash
set -euo pipefail

INSTALL_DIR="${HOME:?HOME must be set}/.local/bin"
BIN_PATH="${INSTALL_DIR}/bundx-init"
RAW_URL="${BUNDX_INIT_RAW_URL:-https://raw.githubusercontent.com/michaelmonetized/bundx-init/main/bin/bundx-init}"

if [[ ! "$RAW_URL" =~ ^https://[^[:space:][:cntrl:]]+$ ]]; then
  printf 'ERROR [bundx-init install]: BUNDX_INIT_RAW_URL must be a valid https:// URL\n' >&2
  exit 1
fi

declare -a CLEANUP_FILES=()
cleanup() {
  local rc=$?
  set +e
  if (( ${#CLEANUP_FILES[@]} > 0 )); then
    rm -f -- "${CLEANUP_FILES[@]}"
  fi
  return "$rc"
}
trap cleanup EXIT

mkdir -p -- "$INSTALL_DIR"
TMP_BIN="$(mktemp -- "$INSTALL_DIR/.bundx-init.XXXXXX")"
CLEANUP_FILES+=("$TMP_BIN")

curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 "$RAW_URL" -o "$TMP_BIN"

if [[ ! -s "$TMP_BIN" ]]; then
  printf 'ERROR [bundx-init install]: downloaded script is empty\n' >&2
  exit 1
fi

if ! bash -n -- "$TMP_BIN"; then
  printf 'ERROR [bundx-init install]: downloaded script failed bash syntax check\n' >&2
  exit 1
fi

chmod 0755 -- "$TMP_BIN"
mv -f -- "$TMP_BIN" "$BIN_PATH"

cat <<EOF
bundx-init installed to:
  $BIN_PATH

If ~/.local/bin is not on your PATH, add this to your shell config:
  export PATH="\$HOME/.local/bin:\$PATH"

Usage:
  bundx-init ~/Projects/my-next-app
EOF
