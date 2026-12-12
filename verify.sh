#!/usr/bin/env bash
# shellcheck disable=SC2088  # ~ in messages is just text
# Checks that provision.sh did its job. Read-only, no sudo.
#
#   bash verify.sh          quick check
#   bash verify.sh --full   also runs docker hello-world
#
# Exits 1 if anything failed (warnings don't count).

set -uo pipefail

# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

FULL=0
[[ "${1:-}" == "--full" ]] && FULL=1

PASS=0; WARNS=0; FAILS=0
pass() { PASS=$((PASS+1));  printf '  %sPASS%s  %-24s %s%s%s\n' "$C_GREEN"  "$C_OFF" "$1" "$C_DIM" "${2:-}" "$C_OFF"; }
warn() { WARNS=$((WARNS+1)); printf '  %sWARN%s  %-24s %s\n'     "$C_YELLOW" "$C_OFF" "$1" "${2:-}"; }
fail() { FAILS=$((FAILS+1)); printf '  %sFAIL%s  %-24s %s\n'     "$C_RED"    "$C_OFF" "$1" "${2:-}"; }
section() { printf '\n%s%s%s\n' "$C_BOLD" "$1" "$C_OFF"; }
skipped() { section "$1"; printf '  %sskipped (turned off in config.sh)%s\n' "$C_DIM" "$C_OFF"; }

# First version-looking number in a command's output.
version_of() {
  local out
  out="$("$@" 2>&1)" || true
  grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' <<<"$out" | sed -n 1p
}

# check_cmd "label" command [version args...]
check_cmd() {
  local label="$1" cmd="$2"; shift 2
  if have "$cmd"; then
    local v; v="$(version_of "$cmd" "${@:---version}")"
    pass "$label" "${v:-installed}"
  else
    fail "$label" "'$cmd' not found on PATH"
  fi
}

# load fnm's node so this works from bash too
have fnm && eval "$(fnm env --shell bash)" && fnm use default >/dev/null 2>&1

printf '%sChecking %s%s\n' "$C_BOLD" "$USER" "$C_OFF"

# ---------------------------------------------------------------------------
section "WSL"
if [[ "$(uname -r)" == *WSL2* || "$(uname -r)" == *microsoft-standard* ]]; then pass "WSL 2" "$(uname -r)"
elif grep -qi microsoft /proc/version 2>/dev/null; then warn "WSL 2" "looks like WSL 1; run 'wsl --set-version Ubuntu 2' in PowerShell"
else warn "WSL" "not running under WSL"
fi
if systemd_running; then pass "systemd"
else fail "systemd" "not running; run 'wsl --shutdown' in PowerShell and reopen Ubuntu"
fi

# ---------------------------------------------------------------------------
section "apt packages (from config.sh)"
for pkg in "${APT_PACKAGES[@]}"; do
  status="$(dpkg-query -W -f='${db:Status-Abbrev} ${Version}' "$pkg" 2>/dev/null)"
  if [[ "$status" == ii* ]]; then pass "$pkg" "${status##* }"
  elif have "$pkg"; then pass "$pkg" "installed outside apt"
  elif ! apt-cache show "$pkg" >/dev/null 2>&1; then warn "$pkg" "not available in this Ubuntu release"
  else fail "$pkg" "not installed; rerun provision.sh"
  fi
done

# ---------------------------------------------------------------------------
section "Commands"
check_cmd "bat"        bat
check_cmd "fd"         fd
check_cmd "lazygit"    lazygit
check_cmd "wslview (open links)" wslview --version
[[ "${BROWSER:-}" == "wslview" ]] && pass "BROWSER" "wslview" || warn "BROWSER" "not set to wslview; rerun provision.sh, then open a new terminal"

# ---------------------------------------------------------------------------
section "Shell"
check_cmd "oh-my-posh" oh-my-posh version
shell_now="$(login_shell)"
if [[ "$shell_now" == *zsh ]]; then pass "default shell" "$shell_now"
else fail "default shell" "is $shell_now; rerun provision.sh"
fi
[[ -f "$HOME/.config/ohmyposh/theme.omp.json" ]] && pass "oh-my-posh theme" "~/.config/ohmyposh/theme.omp.json" || fail "oh-my-posh theme" "~/.config/ohmyposh/theme.omp.json missing"
grep -qxF "$MANAGED_START" "$HOME/.zshrc"  2>/dev/null && pass "~/.zshrc"  || fail "~/.zshrc"  "managed block missing"
grep -qxF "$MANAGED_START" "$HOME/.zshenv" 2>/dev/null && pass "~/.zshenv" || fail "~/.zshenv" "managed block missing"
if have zsh; then
  # zsh with no tty complains about zle; harmless
  zerr="$(zsh -ic 'exit' 2>&1 >/dev/null | grep -v "can't change option: zle")"
  if [[ -z "$zerr" ]]; then pass "zsh starts cleanly"
  else warn "zsh starts cleanly" "startup printed: ${zerr%%$'\n'*}"
  fi
fi

# ---------------------------------------------------------------------------
if (( INSTALL_PYTHON || INSTALL_NODE || INSTALL_GO )); then
  section "Languages"
  if (( INSTALL_PYTHON )); then
    check_cmd "uv" uv
    if have uv; then
      py="$(uv python find "$PYTHON_VERSION" --no-project 2>/dev/null)"
      if [[ -n "$py" ]]; then pass "Python $PYTHON_VERSION" "$("$py" --version 2>&1 | awk '{print $2}')"
      else fail "Python $PYTHON_VERSION" "not installed; run: uv python install $PYTHON_VERSION"
      fi
    fi
  fi
  if (( INSTALL_NODE )); then
    check_cmd "fnm"  fnm
    check_cmd "node" node
    check_cmd "npm"  npm
    check_cmd "pnpm" pnpm
  fi
  (( INSTALL_GO )) && check_cmd "go" go version
else
  skipped "Languages"
fi

# ---------------------------------------------------------------------------
if (( INSTALL_DOCKER )); then
  section "Docker"
  check_cmd "docker" docker
  if have docker; then
    if docker compose version >/dev/null 2>&1; then pass "docker compose" "$(version_of docker compose version)"
    else warn "docker compose" "plugin not found"
    fi
    if docker_group_active; then pass "docker group"
    elif docker_group_listed; then warn "docker group" "added but not active; run 'wsl --shutdown' and reopen Ubuntu"
    else fail "docker group" "$USER is not in it; rerun provision.sh"
    fi
    if docker info >/dev/null 2>&1; then pass "docker daemon" "running, usable without sudo"
    else fail "docker daemon" "not reachable; try: sudo systemctl start docker"
    fi
    if (( FULL )); then
      if docker run --rm hello-world >/dev/null 2>&1; then pass "test container" "hello-world ran"
      else fail "test container" "docker run hello-world failed"
      fi
    fi
  fi
else
  skipped "Docker"
fi

# ---------------------------------------------------------------------------
if (( INSTALL_K8S )); then
  section "Kubernetes"
  check_cmd "kubectl"  kubectl version --client
  check_cmd "k9s"      k9s version --short
  check_cmd "minikube" minikube version --short
  if have minikube && (( INSTALL_DOCKER )); then
    drv="$(minikube config get driver 2>/dev/null)"
    [[ "$drv" == "docker" ]] && pass "minikube driver" "docker" || warn "minikube driver" "is '${drv:-unset}'; run: minikube config set driver docker"
  fi
else
  skipped "Kubernetes"
fi

# ---------------------------------------------------------------------------
if (( INSTALL_GH || INSTALL_CLAUDE_CODE )); then
  section "Dev tools"
  if (( INSTALL_GH )); then
    check_cmd "GitHub CLI" gh
    if have gh; then
      gh auth status >/dev/null 2>&1 && pass "gh login" "logged in" || warn "gh login" "not logged in; run: gh auth login"
    fi
  fi
  (( INSTALL_CLAUDE_CODE )) && check_cmd "Claude Code" claude
else
  skipped "Dev tools"
fi

# ---------------------------------------------------------------------------
section "Git and GitHub"
name="$(git config --global user.name 2>/dev/null)"
email="$(git config --global user.email 2>/dev/null)"
[[ -n "$name"  ]] && pass "git user.name"  "$name"  || fail "git user.name"  "not set"
[[ -n "$email" ]] && pass "git user.email" "$email" || fail "git user.email" "not set"
[[ "$(git config --global init.defaultBranch)" == "main" ]] && pass "default branch" "main" || warn "default branch" "not 'main'"
[[ "$(git config --global core.pager)" == "delta" ]] && pass "git pager" "delta" || warn "git pager" "delta not set as pager"
key_label="$(tilde "$SSH_KEY")"
if [[ -f "$SSH_KEY" ]]; then
  perms="$(stat -c %a "$SSH_KEY")"
  [[ "$perms" == "600" ]] && pass "SSH key" "$key_label" || warn "SSH key" "permissions are $perms; run: chmod 600 $key_label"
else
  fail "SSH key" "$key_label missing"
fi
ssh_out="$(ssh -T -o BatchMode=yes -o ConnectTimeout=10 git@github.com 2>&1 || true)"
if [[ "$ssh_out" == *"successfully authenticated"* ]]; then
  pass "GitHub SSH" "$(grep -oE 'Hi [^!]+' <<<"$ssh_out")"
elif [[ "$ssh_out" == *"passphrase"* || "$ssh_out" == *"Permission denied"* ]]; then
  fail "GitHub SSH" "key not accepted; add $key_label.pub at github.com/settings/ssh/new"
else
  warn "GitHub SSH" "could not check: ${ssh_out%%$'\n'*}"
fi

# ---------------------------------------------------------------------------
section "Folders"
code_label="$(tilde "$CODE_DIR")"
[[ -d "$CODE_DIR" ]] && pass "$code_label" || warn "$code_label" "missing; mkdir -p $code_label"

# ---------------------------------------------------------------------------
echo
printf '%s%d passed%s, %s%d warnings%s, %s%d failed%s\n' \
  "$C_GREEN" "$PASS" "$C_OFF" "$C_YELLOW" "$WARNS" "$C_OFF" "$C_RED" "$FAILS" "$C_OFF"
if (( FAILS )); then
  echo "Rerun provision.sh to fix most failures, then run this again."
  exit 1
fi
(( FULL )) || echo "Tip: 'bash verify.sh --full' also runs a test container."
exit 0
