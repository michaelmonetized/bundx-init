#!/usr/bin/env bash
# Fail-closed local CI verification suite for bundx-init.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: ./scripts/ci-local.sh [options]

Run the local CI verification suite for bundx-init.

Options:
  --strict         Fail if optional tools (node, gitleaks) are unavailable
  --skip-gitleaks  Skip the gitleaks secret scan stage
  -h, --help       Show this help and exit

Environment overrides:
  FLEET_CI_REPO_DIR         Override target repository root directory
  FLEET_CI_STRICT=1         Equivalent to --strict
  FLEET_CI_SKIP_GITLEAKS=1  Equivalent to --skip-gitleaks
  FLEET_CI_SHELLCHECK_STRICT=1 Fail on shellcheck warnings when installed
USAGE
}

die() {
  printf 'ERROR [ci-local]: %s\n' "$*" >&2
  exit 1
}

die_usage() {
  printf 'ERROR [ci-local]: %s\n' "$*" >&2
  exit 2
}

warn() {
  printf 'WARN [ci-local]: %s\n' "$*" >&2
}

is_truthy() {
  [[ "${1:-0}" == "1" ]]
}

bootstrap_path() {
  local new_path="" entry
  local -a preferred=()
  if [[ -n "${HOME:-}" ]]; then
    preferred+=(
      "$HOME/.local/bin"
      "$HOME/.vite-plus/bin"
      "$HOME/.bun/bin"
    )
  fi
  for entry in "${preferred[@]}"; do
    if [[ -d "$entry" ]]; then
      case ":${new_path}:" in
        *":$entry:"*) ;;
        *) new_path="${new_path:+$new_path:}$entry" ;;
      esac
    fi
  done
  local -a old_entries=()
  IFS=':' read -r -a old_entries <<< "${PATH:-}"
  for entry in "${old_entries[@]}"; do
    [[ -n "$entry" ]] || continue
    case ":${new_path}:" in
      *":$entry:"*) ;;
      *) new_path="${new_path:+$new_path:}$entry" ;;
    esac
  done
  export PATH="$new_path"
}

bootstrap_path

STRICT=0
SKIP_GITLEAKS=0
SHELLCHECK_STRICT=0

if is_truthy "${BUNDX_CI_STRICT:-0}" || is_truthy "${FLEET_CI_STRICT:-0}"; then
  STRICT=1
fi
if is_truthy "${BUNDX_CI_SKIP_GITLEAKS:-0}" || is_truthy "${FLEET_CI_SKIP_GITLEAKS:-0}"; then
  SKIP_GITLEAKS=1
fi
if is_truthy "${BUNDX_SHELLCHECK_STRICT:-0}" || is_truthy "${FLEET_CI_SHELLCHECK_STRICT:-0}"; then
  SHELLCHECK_STRICT=1
fi

while (( $# > 0 )); do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --strict)
      STRICT=1
      shift
      ;;
    --skip-gitleaks)
      SKIP_GITLEAKS=1
      shift
      ;;
    *)
      die_usage "unknown option: $1 (try --help)"
      ;;
  esac
done

SCRIPT_REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
RAW_REPO_DIR="${BUNDX_CI_REPO_DIR:-${FLEET_CI_REPO_DIR:-$SCRIPT_REPO_DIR}}"

[[ -n "$RAW_REPO_DIR" ]] || die "target repository directory is empty"
while [[ "$RAW_REPO_DIR" != "/" && "$RAW_REPO_DIR" == */ ]]; do
  RAW_REPO_DIR="${RAW_REPO_DIR%/}"
done
[[ ! -L "$RAW_REPO_DIR" ]] || die "refusing symlink repository directory: $RAW_REPO_DIR"
[[ -d "$RAW_REPO_DIR" ]] || die "target repository directory does not exist: $RAW_REPO_DIR"
REPO_DIR="$(cd -- "$RAW_REPO_DIR" && pwd -P)"

if [[ "${_BUNDX_CI_ACTIVE_REPO:-}" == "$REPO_DIR" ]]; then
  die "refusing nested recursive invocation on $REPO_DIR"
fi
export _BUNDX_CI_ACTIVE_REPO="$REPO_DIR"

command -v python3 >/dev/null 2>&1 || die "python3 is required"

TMP_WORK=""
CLEANUP_DONE=0
cleanup() {
  local rc=$?
  if (( CLEANUP_DONE == 1 )); then
    return "$rc"
  fi
  CLEANUP_DONE=1
  set +e
  if [[ -n "${TMP_WORK:-}" && -d "$TMP_WORK" ]]; then
    rm -rf -- "$TMP_WORK"
  fi
  return "$rc"
}
on_signal() {
  local sig_rc="$1"
  trap - INT TERM HUP
  cleanup
  exit "$sig_rc"
}
trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP

old_umask="$(umask)"
umask 077
TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/bundx-ci.XXXXXX")"
PYCACHE_DIR="$TMP_WORK/pycache"
EMPTY_IGNORE="$TMP_WORK/empty-ignore"
mkdir -p -m 700 -- "$PYCACHE_DIR"
: > "$EMPTY_IGNORE"
umask "$old_umask"

cd -- "$REPO_DIR"

IN_GIT_REPO=0
if command -v git >/dev/null 2>&1; then
  git_top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  if [[ -n "$git_top" && -d "$git_top" ]]; then
    canon_top="$(cd -- "$git_top" && pwd -P)"
    if [[ "$canon_top" == "$REPO_DIR" ]]; then
      IN_GIT_REPO=1
    fi
  fi
fi

stages_run=0
run_stage() {
  local label="$1"
  shift
  local start_s="$SECONDS"
  printf '\n=== [ci-local] %s ===\n' "$label"
  "$@"
  local elapsed=$((SECONDS - start_s))
  printf -- '--- [ci-local] %s OK (%ds) ---\n' "$label" "$elapsed"
  stages_run=$((stages_run + 1))
}

discover_files() {
  local kind="$1"
  local out_file="$2"
  python3 -B - "$kind" "$IN_GIT_REPO" "$out_file" <<'PY'
import os
import subprocess
import sys

kind = sys.argv[1]
in_git = sys.argv[2] == "1"
out_file = sys.argv[3]
skip_dirs = {".git", "node_modules", ".next", "target", ".venv", "__pycache__"}

candidates = []
if in_git:
    proc = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        capture_output=True,
        check=True,
    )
    for raw in proc.stdout.split(b"\0"):
        if not raw:
            continue
        rel = os.fsdecode(raw)
        parts = rel.split(os.sep)
        if any(p in skip_dirs for p in parts[:-1]):
            continue
        candidates.append(rel if rel.startswith("./") else "./" + rel)
else:
    for root, dirs, files in os.walk("."):
        dirs[:] = [d for d in sorted(dirs) if d not in skip_dirs]
        for name in sorted(files):
            rel = os.path.join(root, name)
            candidates.append(rel if rel.startswith("./") else "./" + rel)

found = []
for path in sorted(set(candidates)):
    if os.path.islink(path) or not os.path.isfile(path):
        continue
    base = os.path.basename(path)
    if kind == "bash":
        if base.endswith(".sh"):
            found.append(path)
            continue
        try:
            with open(path, "rb") as f:
                first = f.readline(128)
        except OSError:
            continue
        if first.startswith(b"#!") and b"bash" in first:
            found.append(path)
    elif kind == "python":
        if base.endswith(".py"):
            found.append(path)
    elif kind == "json":
        if base.endswith(".json"):
            found.append(path)
    elif kind == "js":
        if base.endswith((".js", ".mjs", ".cjs")):
            found.append(path)
    else:
        raise ValueError(f"Unknown kind: {kind}")

with open(out_file, "wb") as out:
    for p in found:
        out.write(os.fsencode(p) + b"\0")
PY
}

# Stage 1: zero symlinks outside ./.git
check_zero_symlinks() {
  local links
  links="$(find . -path './.git' -prune -o -type l -print)"
  if [[ -n "$links" ]]; then
    printf 'Symlinks are forbidden in repository:\n%s\n' "$links" >&2
    return 1
  fi
  printf 'Zero symlinks found.\n'
}
run_stage "zero symlinks" check_zero_symlinks

# Stage 2: repository hygiene & standing-rules guard
check_hygiene() {
  local bad_files
  bad_files="$(find . -path './.git' -prune -o \( \
    -name '.DS_Store' -o -name '*.swp' -o -name '*.swo' \
    -o -name '.gitleaks.toml' -o -name '.gitleaksignore' \
  \) -print)"
  if [[ -n "$bad_files" ]]; then
    printf 'Forbidden junk or gitleaks override files found:\n%s\n' "$bad_files" >&2
    return 1
  fi

  python3 -B - "$IN_GIT_REPO" <<'PY'
import os
import re
import subprocess
import sys

in_git = sys.argv[1] == "1"
if in_git:
    raw = subprocess.check_output(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"])
    paths = [os.fsdecode(p) for p in raw.split(b"\0") if p]
else:
    paths = []
    for root, dirs, files in os.walk("."):
        dirs[:] = [d for d in sorted(dirs) if d != ".git"]
        for name in sorted(files):
            paths.append(os.path.join(root, name))

forbidden = [
    ("workstation-path", re.compile("/Users/" + "hustlelaunch")),
    ("workstation-path", re.compile("/home/" + "michael")),
    ("workstation-path", re.compile("/home/" + "ryanr")),
    ("aur-tool", re.compile(r"\b" + "ya" + "y\b")),
    ("aur-tool", re.compile(r"\b" + "pa" + "ru\b")),
    ("aur-tool", re.compile(r"\b" + "make" + "pkg\b")),
    ("aur-tool", re.compile(r"\b" + "PKG" + "BUILD\b")),
    ("aur-url", re.compile("aur\\.arch" + "linux\\.org")),
]

errors = []
for rel in sorted(set(paths)):
    if not os.path.isfile(rel) or os.path.islink(rel):
        continue
    try:
        data = open(rel, "rb").read()
    except OSError:
        continue
    if b"\x00" in data[:4096]:
        continue
    text = data.decode("utf-8", errors="replace")
    for lineno, line in enumerate(text.splitlines(), 1):
        for label, rx in forbidden:
            if rx.search(line):
                errors.append(f"{rel}:{lineno}: forbidden {label}")

if errors:
    sys.stderr.write("\n".join(errors) + "\n")
    sys.exit(1)
print(f"Hygiene & standing-rules check clean ({len(paths)} files).")
PY
}
run_stage "hygiene & standing-rules guard" check_hygiene

# Stage 3: Bash syntax checks (discovers *.sh AND bash shebangs like bin/bundx-init)
discover_files bash "$TMP_WORK/bash.lst"
declare -a sh_files=()
mapfile -d '' sh_files < "$TMP_WORK/bash.lst"
(( ${#sh_files[@]} > 0 )) || die "No Bash scripts found in $REPO_DIR"

check_bash_syntax() {
  local f
  for f in "${sh_files[@]}"; do
    printf 'bash -n -- %s\n' "$f"
    bash -n -- "$f"
  done
}
run_stage "bash -n (${#sh_files[@]} scripts)" check_bash_syntax

if command -v shellcheck >/dev/null 2>&1; then
  if (( SHELLCHECK_STRICT == 1 )); then
    run_stage "shellcheck (strict, ${#sh_files[@]} scripts)" shellcheck -- "${sh_files[@]}"
  else
    run_stage "shellcheck (advisory, ${#sh_files[@]} scripts)" bash -c 'shellcheck -- "$@" || true' _ "${sh_files[@]}"
  fi
fi

# Stage 4: Python syntax check (cache redirected to TMP_WORK)
discover_files python "$TMP_WORK/python.lst"
declare -a py_files=()
mapfile -d '' py_files < "$TMP_WORK/python.lst"
(( ${#py_files[@]} > 0 )) || die "No Python test files found in $REPO_DIR"

check_python_syntax() {
  printf 'py_compile (%d files): %s\n' "${#py_files[@]}" "${py_files[*]}"
  PYTHONPYCACHEPREFIX="$PYCACHE_DIR" python3 -B -m py_compile "${py_files[@]}"
}
run_stage "python3 py_compile (${#py_files[@]} files)" check_python_syntax

# Stage 5: JSON & JS/MJS syntax checks
discover_files json "$TMP_WORK/json.lst"
declare -a json_files=()
mapfile -d '' json_files < "$TMP_WORK/json.lst"
if (( ${#json_files[@]} > 0 )); then
  check_json() {
    python3 -B - "${json_files[@]}" <<'PY'
import json
import sys

for path in sys.argv[1:]:
    with open(path, "r", encoding="utf-8") as fh:
        json.load(fh)
    print(f"json ok: {path}")
PY
  }
  run_stage "JSON validation (${#json_files[@]} files)" check_json
fi

discover_files js "$TMP_WORK/js.lst"
declare -a js_files=()
mapfile -d '' js_files < "$TMP_WORK/js.lst"
(( ${#js_files[@]} > 0 )) || die "No JS/MJS files found in $REPO_DIR"

if command -v node >/dev/null 2>&1; then
  check_js_syntax() {
    local f
    for f in "${js_files[@]}"; do
      printf 'node --check -- %s\n' "$f"
      node --check -- "$f"
    done
  }
  run_stage "node --check (${#js_files[@]} JS/MJS files)" check_js_syntax
elif (( STRICT == 1 )); then
  die "node not found on PATH (required by --strict / FLEET_CI_STRICT=1)"
else
  warn "node not installed; skipping JS syntax check"
fi

# Stage 6: Offline hermetic unittest suite
[[ -d tests ]] && [[ -n "$(find tests -maxdepth 3 -type f -name 'test_*.py' -print -quit)" ]] \
  || die "No tests/test_*.py suite found in $REPO_DIR"

if ! command -v node >/dev/null 2>&1; then
  die "node is required to execute bundx-init offline tests"
fi

run_unittests() {
  PYTHONDONTWRITEBYTECODE=1 \
    PYTHONPYCACHEPREFIX="$PYCACHE_DIR" \
    python3 -B -m unittest discover -s tests -v
}
run_stage "python3 offline unittest suite" run_unittests

# Stage 7: Fail-closed gitleaks secret scan
if (( SKIP_GITLEAKS == 0 )); then
  if command -v gitleaks >/dev/null 2>&1; then
    run_gitleaks_scan() {
      if (( IN_GIT_REPO == 1 )) && git rev-parse --verify HEAD >/dev/null 2>&1; then
        printf 'gitleaks git scan...\n'
        env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML \
          gitleaks git --redact --no-banner --ignore-gitleaks-allow --gitleaks-ignore-path "$EMPTY_IGNORE"
      fi
      printf 'gitleaks dir scan...\n'
      env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML \
        gitleaks dir --redact --no-banner --ignore-gitleaks-allow --gitleaks-ignore-path "$EMPTY_IGNORE" -- .
    }
    run_stage "gitleaks secret scan" run_gitleaks_scan
  elif (( STRICT == 1 )); then
    die "gitleaks not found on PATH (required by --strict / FLEET_CI_STRICT=1)"
  else
    warn "gitleaks not installed; skipping secret scan"
  fi
fi

printf '\n[ci-local] ALL STAGES PASSED (%d stages)\n' "$stages_run"
