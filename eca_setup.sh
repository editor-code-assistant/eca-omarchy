#!/usr/bin/env bash
# Bootstrap script for the omarchy-eca plugin.
#
# The plugin manages its own runtime dependencies — bb (Babashka) and the
# eca server — as part of normal operation.  This script runs on every shell
# start, ensuring both are present and the plugin can start working
# immediately.  It is idempotent: when both binaries already exist it
# completes in under 100 ms without any network access.
#
# Requires only: bash, curl, unzip, tar, sha256sum  (all standard on Arch/Omarchy).
#
# SECURITY: only the exact versions pinned in pinned-versions.txt are ever
# downloaded, and each archive must match its pinned SHA-256 before it is
# extracted or executed.  Nothing is resolved from "latest" at runtime.
#
# Streams one JSON line per step to stdout so the QML UI shows live progress:
#
#   {"step":"checking"}
#   {"step":"downloading","what":"bb","message":"Downloading Babashka…"}
#   {"step":"downloading","what":"eca","message":"Downloading ECA 0.161.2…"}
#   {"step":"done","bb":"/home/…/.local/bin/bb",
#    "eca":"/home/…/.local/bin/eca","ecaVersion":"0.161.2"}
#   {"step":"error","message":"…"}
#
# Also appends to ~/.cache/omarchy-eca/setup.log.
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PINS_FILE="$PLUGIN_DIR/pinned-versions.txt"
INSTALL_DIR="$HOME/.local/bin"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/omarchy-eca"
LOG="$CACHE_DIR/setup.log"
TMP_DIR="$CACHE_DIR/setup-tmp"

mkdir -p "$INSTALL_DIR" "$CACHE_DIR"
chmod 700 "$CACHE_DIR" 2>/dev/null || true   # logs may contain workspace paths and server output

# ── JSON helpers (pure bash — no python/jq required) ────────────────────────

json_str() {
  local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/\\n}"; s="${s//$'\r'/}"
  printf '%s' "\"$s\""
}

emit() {
  printf '%s\n' "$1"
  printf '[%s] %s\n' "$(date -Iseconds 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$LOG"
}

emit_step() {     # emit_step key val key val …
  local json="{\"step\":$(json_str "$1")"; shift
  while [[ $# -ge 2 ]]; do json+=",$(json_str "$1"):$(json_str "$2")"; shift 2; done
  emit "${json}}"
}

die() {
  local MJ; MJ=$(json_str "$*")
  emit "{\"step\":\"error\",\"message\":${MJ}}"
  printf '[%s] ERROR: %s\n' "$(date -Iseconds 2>/dev/null || date -u)" "$*" >> "$LOG"
  exit 1
}

log() { printf '[%s] %s\n' "$(date -Iseconds 2>/dev/null || date -u)" "$*" >> "$LOG"; }

# ── Platform ─────────────────────────────────────────────────────────────────

ARCH=$(uname -m)

bb_platform()  {
  case "$ARCH" in
    x86_64)  echo "linux-amd64-static" ;;
    aarch64) echo "linux-aarch64-static" ;;
    *)       die "Unsupported architecture: $ARCH" ;;
  esac
}

eca_platform() {
  case "$ARCH" in
    x86_64)  echo "static-linux-amd64" ;;
    aarch64) echo "linux-aarch64" ;;
    *)       die "Unsupported architecture: $ARCH" ;;
  esac
}

# ── Download helper ──────────────────────────────────────────────────────────

# pin_lookup component platform → prints "<version> <sha256>" from the
# reviewed pin file; returns non-zero when there is no matching entry.
pin_lookup() {
  [[ -r "$PINS_FILE" ]] || return 1
  awk -v c="$1" -v p="$2" \
    '$1 !~ /^#/ && $1 == c && $3 == p { print $2, $4; found = 1; exit } END { exit !found }' \
    "$PINS_FILE"
}

download() {     # download URL dest
  log "GET $1"
  # --proto/--proto-redir keep every hop on HTTPS; the pinned digest is still
  # the real integrity check.
  curl -fL --silent --show-error --proto '=https' --proto-redir '=https' \
       --connect-timeout 30 --max-time 300 \
       --output "$2" "$1" 2>>"$LOG" || die "Download failed: $1"
  [[ -s "$2" ]] || die "Empty download: $1"
}

verify_sha256() {   # verify_sha256 file expected_sha256 label
  local actual
  actual=$(sha256sum "$1" | awk '{print $1}')
  [[ "$actual" == "$2" ]] \
    || die "$3 checksum mismatch (expected $2, got $actual) — refusing to execute"
  log "$3 sha256 verified: $actual"
}

# ── Version helper ───────────────────────────────────────────────────────────

get_version() { "$1" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true; }

# ── Find existing binaries ───────────────────────────────────────────────────

find_bb() {
  [[ -x "$INSTALL_DIR/bb" ]] && { echo "$INSTALL_DIR/bb"; return; }
  command -v bb 2>/dev/null || true
}

find_eca() {
  for f in "$INSTALL_DIR/eca" \
            "$HOME/.local/bin/eca" \
            "$HOME/.emacs.d/eca/eca" \
            "$HOME/.config/emacs/eca/eca" \
            "$HOME/em/eca/eca" \
            "$HOME/.local/share/nvim/eca/eca" \
            "$HOME/.cache/eca/bin/eca"; do
    [[ -x "$f" ]] && { echo "$f"; return; }
  done
  command -v eca 2>/dev/null || true
}

# ── Install bb ───────────────────────────────────────────────────────────────

install_bb() {
  local platform pin version sha archive url
  platform=$(bb_platform)
  pin=$(pin_lookup bb "$platform") || die "No pinned Babashka for $platform in $PINS_FILE"
  read -r version sha <<<"$pin"
  archive="babashka-${version}-${platform}.tar.gz"
  url="https://github.com/babashka/babashka/releases/download/v${version}/${archive}"

  emit_step "downloading" \
    "what"    "bb" \
    "version" "$version" \
    "message" "Downloading Babashka ${version}…"

  rm -rf "$TMP_DIR"; mkdir -p "$TMP_DIR"
  download "$url" "$TMP_DIR/bb.tar.gz"
  verify_sha256 "$TMP_DIR/bb.tar.gz" "$sha" "Babashka"

  tar -xzf "$TMP_DIR/bb.tar.gz" -C "$TMP_DIR" bb
  "$TMP_DIR/bb" --version >>"$LOG" 2>&1 || die "Downloaded bb failed smoke test"
  mv "$TMP_DIR/bb" "$INSTALL_DIR/bb"
  rm -rf "$TMP_DIR"
  log "Installed bb $version → $INSTALL_DIR/bb"
}

# ── Install eca ──────────────────────────────────────────────────────────────

install_eca() {
  local platform pin version sha url
  platform=$(eca_platform)
  pin=$(pin_lookup eca "$platform") || die "No pinned eca for $platform in $PINS_FILE"
  read -r version sha <<<"$pin"
  url="https://github.com/editor-code-assistant/eca/releases/download/${version}/eca-native-${platform}.zip"

  emit_step "downloading" \
    "what"    "eca" \
    "version" "$version" \
    "message" "Downloading ECA ${version}…"

  rm -rf "$TMP_DIR"; mkdir -p "$TMP_DIR"
  download "$url" "$TMP_DIR/eca.zip"
  verify_sha256 "$TMP_DIR/eca.zip" "$sha" "eca"

  unzip -qq -o "$TMP_DIR/eca.zip" -d "$TMP_DIR/eca-extract" 2>>"$LOG" \
    || die "Could not extract eca zip"

  local extracted
  extracted=$(find "$TMP_DIR/eca-extract" -name "eca" -type f | head -1)
  [[ -n "$extracted" ]] || die "eca binary not found in downloaded zip"

  # Atomic install: write to .new, verify, rename
  cp "$extracted" "$INSTALL_DIR/eca.new"
  chmod +x "$INSTALL_DIR/eca.new"
  "$INSTALL_DIR/eca.new" --version >>"$LOG" 2>&1 || { rm -f "$INSTALL_DIR/eca.new"; die "Downloaded eca binary failed smoke test"; }
  mv "$INSTALL_DIR/eca.new" "$INSTALL_DIR/eca"
  printf '%s' "$version" > "$CACHE_DIR/managed-eca"   # eca_install.bb may upgrade only binaries we installed
  rm -rf "$TMP_DIR"
  log "Installed eca $version → $INSTALL_DIR/eca"
}

# ── Main ─────────────────────────────────────────────────────────────────────

log "=== eca_setup.sh starting (arch=$ARCH) ==="
emit_step "checking"

BB=$(find_bb)
if [[ -z "$BB" ]]; then
  install_bb
  BB="$INSTALL_DIR/bb"
else
  log "bb: $BB ($(get_version "$BB"))"
fi

ECA=$(find_eca)
if [[ -z "$ECA" ]]; then
  install_eca
  ECA="$INSTALL_DIR/eca"
else
  log "eca: $ECA ($(get_version "$ECA"))"
fi

ECA_VERSION=$(get_version "$ECA")

BB_J=$(json_str "$BB"); ECA_J=$(json_str "$ECA"); VER_J=$(json_str "$ECA_VERSION")
emit "{\"step\":\"done\",\"bb\":${BB_J},\"eca\":${ECA_J},\"ecaVersion\":${VER_J}}"
log "=== done: bb=$BB eca=$ECA ($ECA_VERSION) ==="
