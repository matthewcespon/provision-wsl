#!/usr/bin/env bash
# Connects Claude Code to Jira and Confluence (Atlassian Cloud only).
# Run it after provision.sh, once you've logged in to claude.
# You sign in with your own Atlassian account. Safe to run again.
#
#   bash connect-atlassian.sh
set -uo pipefail

NAME="atlassian"
URL="https://mcp.atlassian.com/v2/mcp"

die() { echo "error: $*" >&2; exit 1; }
connected() { grep -q "Status:.*Connected" <<<"$(claude mcp get "$NAME" 2>/dev/null)"; }

# claude installs here, which may not be on PATH in this shell yet
export PATH="$HOME/.local/bin:$PATH"

# project servers in the current folder could hide ours, so work from home
cd "$HOME" || exit 1

command -v claude >/dev/null || die "claude isn't installed. Run provision.sh first."
claude auth status >/dev/null 2>&1 || die "claude isn't logged in. Run: claude auth login"

if current=$(claude mcp get "$NAME" 2>/dev/null); then
  grep -qF "URL: $URL" <<<"$current" ||
    die "you already have a different server called '$NAME'. Check it with: claude mcp get $NAME"
  echo "$NAME is already added"
else
  # user scope = available in every project, not just this folder
  claude mcp add --transport http --scope user "$NAME" "$URL" || die "couldn't add the server"
fi

if connected; then
  echo "already signed in"
else
  echo "Opening your browser to sign in to Atlassian..."
  if ! claude mcp login "$NAME"; then
    echo
    echo "That didn't work. Trying again with a link you can open yourself."
    claude mcp login --no-browser "$NAME" || die "sign-in failed. Run this script again to retry."
  fi
  connected || die "signed in, but claude can't connect. Check: claude mcp get $NAME"
fi

echo
echo "Done. Start claude (restart it if it's already open) and try:"
echo "  list my open Jira tickets"
