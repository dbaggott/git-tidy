#!/usr/bin/env bash
# git-tidy installer — downloads the latest git-tidy release into PREFIX/bin.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/dbaggott/git-tidy/main/install.sh | bash
#
# Env overrides:
#   PREFIX  Install prefix (default: $HOME/.local). Binary goes in $PREFIX/bin.
#   REF     Git ref to install from (default: the latest GitHub release).
#           Use a tag like v0.1.0 for a pinned install, or main for unreleased.

set -euo pipefail

PREFIX="${PREFIX:-$HOME/.local}"
REF="${REF:-}"

# Tag of the latest GitHub release, so every install channel ships the same
# vetted artifact instead of whatever is on main. Resolved by following the
# releases/latest redirect to /releases/tag/<tag> — unlike the API, the
# redirect is not rate-limited. With no releases it lands on /releases.
latest_release_tag() {
  local url
  url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' \
    "https://github.com/dbaggott/git-tidy/releases/latest")" || return 1
  case "$url" in
    */releases/tag/*) printf '%s\n' "${url##*/}" ;;
    *) return 1 ;;
  esac
}

if [[ -z "$REF" ]]; then
  REF="$(latest_release_tag)" || REF=""
  if [[ -z "$REF" ]]; then
    echo "install: could not determine the latest release (set REF=main to install from main)" >&2
    exit 1
  fi
fi
BINDIR="$PREFIX/bin"
URL="https://raw.githubusercontent.com/dbaggott/git-tidy/$REF/git-tidy"
TARGET="$BINDIR/git-tidy"

mkdir -p "$BINDIR"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

echo "Downloading git-tidy from $URL"
curl -fsSL "$URL" -o "$tmp"

# Sanity check: must be a bash script.
if ! grep -q '^#!/usr/bin/env bash' < <(head -1 "$tmp"); then
  echo "install: downloaded file does not look like git-tidy" >&2
  exit 1
fi

chmod +x "$tmp"
fresh_install=true
[[ -e "$TARGET" ]] && fresh_install=false
mv "$tmp" "$TARGET"
trap - EXIT

installed_version="$("$TARGET" --version 2>/dev/null || echo 'git-tidy (unknown)')"
echo "Installed: $TARGET ($installed_version)"

case ":$PATH:" in
  *":$BINDIR:"*) ;;
  *)
    echo
    echo "Note: $BINDIR is not in your PATH. Add this to your shell profile:"
    echo "  export PATH=\"$BINDIR:\$PATH\""
    ;;
esac

# The rc file that sets up completion, for the shells --completion covers.
completion_shell="${SHELL##*/}"
case "$completion_shell" in
  zsh) rc='.zshrc, after compinit' ;;
  bash) if [[ "$(uname)" == Darwin ]]; then rc='.bash_profile'; else rc='.bashrc'; fi ;;
  *) rc='' ;;
esac
if [[ "$fresh_install" == true && -n "$rc" ]]; then
  echo
  echo "Tab completion: add this to ~/$rc:"
  echo "  eval \"\$(git-tidy --completion $completion_shell)\""
fi
