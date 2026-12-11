#!/usr/bin/env bash
# Maintainer tool: bump pinned-versions.txt to new bb / eca releases.
#
#   tools/update-pins.sh                       # latest bb and latest eca
#   tools/update-pins.sh --bb 1.13.231 --eca 0.178.0
#
# For every asset the digest is read from GitHub's release metadata AND from the
# upstream-published .sha256 file, the archive is downloaded and hashed, and all
# three must agree before the pin file is rewritten.  Review the resulting diff
# before committing: it is what end users will execute.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

bb_ver="" eca_ver=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bb)  bb_ver="${2#v}"; shift 2 ;;
    --eca) eca_ver="${2#v}"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 1 ;;
  esac
done

api() { curl -fsSL -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$1"; }
latest() { api "$1/releases/latest" | grep -m1 '"tag_name"' | sed 's/.*"\([^"]*\)".*/\1/'; }

[[ -n "$bb_ver"  ]] || bb_ver=$(latest babashka/babashka);                 bb_ver="${bb_ver#v}"
[[ -n "$eca_ver" ]] || eca_ver=$(latest editor-code-assistant/eca);        eca_ver="${eca_ver#v}"

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# pin_row component version platform url tag repo asset
pin_row() {
  local comp="$1" ver="$2" plat="$3" url="$4" tag="$5" repo="$6" asset="$7"
  local f="$work/$asset" api_sha pub_sha got
  curl -fsSL --proto '=https' --proto-redir '=https' -o "$f" "$url"
  got=$(sha256sum "$f" | awk '{print $1}')
  pub_sha=$(curl -fsSL "${url}.sha256" | awk '{print $1}')
  api_sha=$(api "$repo/releases/tags/$tag" | python3 -c '
import json, sys
for a in json.load(sys.stdin)["assets"]:
    if a["name"] == sys.argv[1] and a.get("digest", "").startswith("sha256:"):
        print(a["digest"].split(":", 1)[1])' "$asset")
  [[ "$got" == "$pub_sha" ]] || { echo "MISMATCH $asset: download=$got published=$pub_sha" >&2; exit 1; }
  if [[ -n "$api_sha" && "$got" != "$api_sha" ]]; then
    echo "MISMATCH $asset: download=$got api=$api_sha" >&2; exit 1
  fi
  [[ -n "$api_sha" ]] || echo "warning: no API digest for $asset (compared download vs published only)" >&2
  printf '%-3s %-8s %-20s %s\n' "$comp" "$ver" "$plat" "$got"
}

bb_base="https://github.com/babashka/babashka/releases/download/v${bb_ver}"
eca_base="https://github.com/editor-code-assistant/eca/releases/download/${eca_ver}"

rows=$(
  for plat in linux-amd64-static linux-aarch64-static; do
    a="babashka-${bb_ver}-${plat}.tar.gz"
    pin_row bb "$bb_ver" "$plat" "$bb_base/$a" "v${bb_ver}" babashka/babashka "$a"
  done
  for plat in static-linux-amd64 linux-aarch64; do
    a="eca-native-${plat}.zip"
    pin_row eca "$eca_ver" "$plat" "$eca_base/$a" "${eca_ver}" editor-code-assistant/eca "$a"
  done
)

# Keep the explanatory header, replace the data rows.
{ grep -E '^(#|$)' pinned-versions.txt; printf '%s\n' "$rows"; } > "$work/new"
mv "$work/new" pinned-versions.txt
echo "Updated pinned-versions.txt:"; printf '%s\n' "$rows"
