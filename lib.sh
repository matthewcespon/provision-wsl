# Shared bits for provision.sh and verify.sh. Sourced, not run.
# shellcheck shell=bash disable=SC2034

PROVISION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER="${USER:-$(id -un)}"   # unset in some containers

# shellcheck source=config.sh
. "$PROVISION_DIR/config.sh"
if [[ -f "$PROVISION_DIR/config.local.sh" ]]; then
  # shellcheck disable=SC1091
  . "$PROVISION_DIR/config.local.sh"
fi

# --- output ---
if [[ -t 1 ]]; then
  C_BLUE=$'\e[34m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_RED=$'\e[31m'
  C_DIM=$'\e[2m'; C_BOLD=$'\e[1m'; C_OFF=$'\e[0m'
else
  C_BLUE=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_DIM=""; C_BOLD=""; C_OFF=""
fi

have() { command -v "$1" >/dev/null 2>&1; }

# --- PATH ---
# Where the tools end up. provision.sh writes the same list to ~/.zshenv.
PATH_DIRS=("$HOME/.local/bin" "$HOME/.local/share/fnm" /usr/local/go/bin "$HOME/go/bin")
PATH="$(IFS=:; echo "${PATH_DIRS[*]}"):$PATH"
export PATH

# Markers around our part of ~/.zshrc and ~/.zshenv
MANAGED_START="# >>> provision.sh managed block >>>"
MANAGED_END="# <<< provision.sh managed block <<<"

# --- state checks ---
# (reads /proc because minimal images don't ship ps)
systemd_running()   { [[ "$(cat /proc/1/comm 2>/dev/null)" == "systemd" ]]; }
login_shell()       { getent passwd "$USER" | cut -d: -f7; }
docker_group_active() { [[ " $(id -nG) " == *" docker "* ]]; }   # this session
docker_group_listed() { id -nG "$USER" | grep -qw docker; }    # /etc/group, needs a new login

# /home/you/x -> ~/x
tilde() { printf '%s' "${1/#$HOME/\~}"; }
