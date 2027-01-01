#!/usr/bin/env bash
# shellcheck disable=SC2088  # ~ in messages is just text
# Sets up a fresh Ubuntu on WSL for dev work, or checks an existing setup.
#
#   bash provision.sh           install or update everything
#   bash provision.sh --verbose same, but show all the output as it runs
#   bash provision.sh --check   check the setup, change nothing
#   bash provision.sh --only docker,go     just these steps (works with --check)
#
# What gets installed is set in config.sh. Safe to rerun.

set -uo pipefail

SCRIPT_VERSION=4.1.0   # same as the release tag (plain VERSION is taken by /etc/os-release)

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER="${USER:-$(id -un)}"   # unset in some containers

usage() {
  cat <<'EOF'
usage: bash provision.sh [options]

  (no options)       install or update everything in config.sh
  --only NAME,NAME   just these steps, e.g. --only docker,go
  --verbose          show all the output instead of a spinner
  --check            check the setup, change nothing
  --version          print the version
  --help             this text
EOF
}

MODE=install
VERBOSE=0
ONLY=()
while (( $# )); do
  case "$1" in
    --verbose) VERBOSE=1 ;;
    --check)   MODE=check ;;
    --only)    IFS=, read -ra ONLY <<<"${2:-}"
               (( ${#ONLY[@]} )) || { echo "--only needs a name, e.g. --only docker" >&2; exit 2; }
               shift ;;
    --version) echo "provision.sh $SCRIPT_VERSION"; exit 0 ;;
    -h|--help) usage; exit 0 ;;
    *)         echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# --- config ---
# shellcheck source=config.sh
. "$DIR/config.sh"
if [[ -f "$DIR/config.local.sh" ]]; then
  # shellcheck disable=SC1091
  . "$DIR/config.local.sh"
fi

# Every tool this script knows, in install order. config.sh picks from these.
ALL_TOOLS=(ohmyposh python node go docker k8s gh claude)
declare -A TITLE=(
  [ohmyposh]="oh-my-posh" [python]="Python (uv)" [node]="Node (fnm + pnpm)" [go]="Go"
  [docker]="Docker" [k8s]="Kubernetes (kubectl, k9s, minikube)" [gh]="GitHub CLI" [claude]="Claude Code"
)
if ! declare -p TOOLS >/dev/null 2>&1; then
  echo "config.sh: TOOLS is missing. To skip a tool, put a # in front of its line inside the list." >&2
  echo "  e.g. TOOLS=(${ALL_TOOLS[*]})" >&2
  exit 1
fi
for t in "${TOOLS[@]}"; do
  if [[ -z "${TITLE[$t]:-}" ]]; then
    echo "config.sh: unknown tool '$t' (known: ${ALL_TOOLS[*]})" >&2
    exit 1
  fi
done
has_tool() { [[ " ${TOOLS[*]} " == *" $1 "* ]]; }

# The steps that always run, unless --only leaves them out.
BASE=(systemd apt git ssh shell)
for t in "${ONLY[@]}"; do
  if [[ " ${BASE[*]} ${ALL_TOOLS[*]} " != *" $t "* ]]; then
    echo "--only: unknown step '$t' (known: ${BASE[*]} ${ALL_TOOLS[*]})" >&2
    exit 2
  fi
done
# Does this step run? --only wins over TOOLS, so you can add k8s just once.
step_on() {
  if (( ${#ONLY[@]} )); then [[ " ${ONLY[*]} " == *" $1 "* ]]
  else [[ " ${BASE[*]} " == *" $1 "* ]] || has_tool "$1"
  fi
}

# --- output ---
if [[ -t 1 ]]; then
  C_BLUE=$'\e[34m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_RED=$'\e[31m'
  C_DIM=$'\e[2m'; C_BOLD=$'\e[1m'; C_OFF=$'\e[0m'
  CLEAR_LINE=$'\r\e[K'
else
  C_BLUE=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_DIM=""; C_BOLD=""; C_OFF=""; CLEAR_LINE=""
fi

have()    { command -v "$1" >/dev/null 2>&1; }
info()    { printf '%s==>%s %s\n' "$C_BLUE" "$C_OFF" "$*"; }
ok()      { say "$C_GREEN✓$C_OFF" "$*"; }
note()    { say "$C_DIM·$C_OFF" "$*"; }
warn()    { say "$C_YELLOW!$C_OFF" "$*" >&2; }

# During a step normal output goes to the log, and fd 3 is the screen.
IN_STEP=0
say() {
  if (( IN_STEP )); then printf '%s  %s %s\n' "$CLEAR_LINE" "$1" "$2" >&3; fi
  printf '  %s %s\n' "$1" "$2"
}
heading() { printf '\n%s%s%s\n' "$C_BOLD" "$1" "$C_OFF"; }

# Title in a line across the terminal:  rule "Docker" "6/12"  ->  ── 6/12  Docker ─────
rule() {
  local title="$1" count="${2:-}" cols="" line
  [[ -t 1 ]] && cols="$(stty size 2>/dev/null </dev/tty | cut -d' ' -f2)"
  (( ${cols:-0} > 0 )) || cols=80
  local used=$(( ${#title} + 4 ))
  if [[ -n "$count" ]]; then used=$(( used + ${#count} + 2 )); fi
  line="$(printf '%*s' "$(( cols > used ? cols - used : 0 ))" '')"
  printf '\n%s──%s %s%s%s%s %s%s%s\n' "$C_BLUE" "$C_OFF" "${count:+$C_BLUE$count$C_OFF  }" \
    "$C_BOLD" "$title" "$C_OFF" "$C_BLUE" "${line// /─}" "$C_OFF"
}

# 75 -> 1m 15s
duration() { if (( $1 < 60 )); then echo "${1}s"; else echo "$(( $1 / 60 ))m $(( $1 % 60 ))s"; fi; }

# --check results: report PASS|WARN|FAIL label [detail]
PASSES=0; WARNS=0; FAILS=0
FAIL_LINES=(); WARN_LINES=()   # repeated at the end
report() {
  local color line
  case "$1" in
    PASS) color=$C_GREEN;  PASSES=$((PASSES+1)) ;;
    WARN) color=$C_YELLOW; WARNS=$((WARNS+1)) ;;
    FAIL) color=$C_RED;    FAILS=$((FAILS+1)) ;;
  esac
  line="$(printf '  %s%s%s  %-24s %s' "$color" "$1" "$C_OFF" "$2" "${3:-}")"
  echo "$line"
  case "$1" in
    FAIL) FAIL_LINES+=("$line") ;;
    WARN) WARN_LINES+=("$line") ;;
  esac
}

# First version-looking number in a command's output.
version_of() {
  local out
  out="$("$@" 2>&1)" || true
  grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' <<<"$out" | sed -n 1p
}

# check_cmd "label" command [version args...]
check_cmd() {
  local label="$1" cmd="$2"; shift 2
  if have "$cmd"; then report PASS "$label" "$(version_of "$cmd" "${@:---version}")"
  else report FAIL "$label" "'$cmd' not found on PATH"
  fi
}

# --- PATH and state ---
# Where the tools end up. The shell step writes the same list to ~/.zshenv.
PATH_DIRS=("$HOME/.local/bin" "$HOME/.local/share/fnm" /usr/local/go/bin "$HOME/go/bin")
PATH="$(IFS=:; echo "${PATH_DIRS[*]}"):$PATH"
export PATH

MANAGED_START="# >>> provision.sh managed block >>>"
MANAGED_END="# <<< provision.sh managed block <<<"

# (reads /proc because minimal images don't ship ps)
systemd_running()     { [[ "$(cat /proc/1/comm 2>/dev/null)" == "systemd" ]]; }
login_shell()         { getent passwd "$USER" | cut -d: -f7; }
docker_group_active() { [[ " $(id -nG) " == *" docker "* ]]; }   # this session
docker_group_listed() { grep -qw docker <<<"$(id -nG "$USER")"; }   # /etc/group, needs a new login

# /home/you/x -> ~/x
tilde() { printf '%s' "${1/#$HOME/\~}"; }

# ssh -T exits 1 even when it works, so check the message instead.
github_ssh_ok() { local out; out="$(ssh -T "$@" git@github.com 2>&1 || true)"; [[ "$out" == *"successfully authenticated"* ]]; }

# --- install helpers ---
FAILED_STEPS=()
STEP=0
STEPS=0
for t in "${BASE[@]}" "${ALL_TOOLS[@]}"; do if step_on "$t"; then STEPS=$((STEPS+1)); fi; done

# What a step can change, one "label<tab>value" per line. run_step compares it
# before and after for the summary. Files give a checksum, starting with #.
file_state() { if [[ -f "$1" ]]; then printf '%s\t#%s\n' "$(tilde "$1")" "$(cksum < "$1")"; fi; }
cmd_state() {  # cmd_state "label" command version-args...
  local version; version="$(version_of "${@:2}")"
  if have "$2" && [[ -n "$version" ]]; then printf '%s\t%s\n' "$1" "$version"; fi
}
systemd_state() { file_state /etc/wsl.conf; }
apt_state() {
  dpkg-query -W -f='${db:Status-Abbrev}\t${binary:Package}\t${Version}\n' |
    awk -F'\t' '$1 ~ /^ii/ { print "pkg:" $2 "\t" $3 }'
  file_state "$HOME/.local/bin/wslview"
}
git_state() { file_state "$HOME/.gitconfig"; file_state "$HOME/.config/git/config"; }
ssh_state() {
  file_state "$SSH_KEY"; file_state "$HOME/.ssh/config"; file_state "$HOME/.ssh/known_hosts"
}
shell_state() {
  file_state "$HOME/.zshrc"; file_state "$HOME/.zshenv"
  printf 'default shell\t%s\n' "$(basename "$(login_shell)")"
}
ohmyposh_state() {
  cmd_state "oh-my-posh" oh-my-posh version
  file_state "$HOME/.config/ohmyposh/theme.omp.json"
}
python_state() {
  cmd_state "uv" uv --version
  local py; py="$(uv python find "$PYTHON_VERSION" --no-project)"
  if [[ -n "$py" ]]; then cmd_state "Python" "$py" --version; fi
}
node_state() {
  cmd_state "fnm" fnm --version
  eval "$(fnm env --shell bash)"
  cmd_state "Node" node --version
  cmd_state "pnpm" pnpm --version
}
go_state() { cmd_state "Go" /usr/local/go/bin/go version; }
docker_state() {
  cmd_state "Docker" docker --version
  cmd_state "lazydocker" lazydocker --version
  if docker_group_listed; then printf 'docker group for %s\t#\n' "$USER"; fi
}
k8s_state() {
  cmd_state "kubectl" kubectl version --client
  cmd_state "k9s" k9s version --short
  cmd_state "minikube" minikube version --short
}
gh_state() { cmd_state "GitHub CLI" gh --version; }
claude_state() { cmd_state "Claude Code" claude --version; }

state_of() { ( set +eu; "$1_state" ) 2>/dev/null || true; }

CHANGES=()
UNCHANGED=0
# add_changes "before" "after" -> fills CHANGES, returns 1 if nothing changed
add_changes() {
  local label value installed=0 upgraded=0 count=${#CHANGES[@]}
  local -A old=()
  while IFS=$'\t' read -r label value; do
    if [[ -n "$label" ]]; then old[$label]="$value"; fi
  done <<<"$1"
  while IFS=$'\t' read -r label value; do
    if [[ -z "$label" || "${old[$label]-none}" == "$value" ]]; then continue; fi
    case "$label:${old[$label]+had}:$value" in
      pkg:*:had:*) upgraded=$((upgraded+1)) ;;
      pkg:*)       installed=$((installed+1)) ;;
      *:had:\#*)   CHANGES+=("$label updated") ;;
      *::\#*)      CHANGES+=("$label added") ;;
      *:had:*)     CHANGES+=("$label ${old[$label]} → $value") ;;
      *)           CHANGES+=("$label $value installed") ;;
    esac
  done <<<"$2"
  if (( installed + upgraded )); then CHANGES+=("apt packages: $installed installed, $upgraded upgraded"); fi
  (( ${#CHANGES[@]} > count ))
}

LOG="$HOME/.cache/provision.log"
SPINNER_PID=""

# "⠹ installing...  14s" on the current line until stop_spinner.
start_spinner() {
  [[ -t 1 ]] || return 0
  printf '\e[?25l'   # hide the cursor
  (
    trap '' INT
    trap 'exit 0' TERM
    frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏); i=0; start=$SECONDS
    while kill -0 "$$" 2>/dev/null; do
      printf '\r  %s%s%s installing...  %s%s%s\e[K' "$C_BLUE" "${frames[i++ % 10]}" "$C_OFF" \
        "$C_DIM" "$(duration $((SECONDS - start)))" "$C_OFF"
      sleep 0.1
    done
  ) 2>/dev/null &
  SPINNER_PID=$!
}
stop_spinner() {
  [[ -n "$SPINNER_PID" ]] || return 0
  kill "$SPINNER_PID" 2>/dev/null || true
  wait "$SPINNER_PID" 2>/dev/null || true
  SPINNER_PID=""
  printf '%s\e[?25h' "$CLEAR_LINE"
}

# Each step runs in a subshell so one failure doesn't stop the rest. The full
# output goes to $LOG, the screen only gets ok/note/warn (unless --verbose).
run_step() {
  local name="$1" start=$SECONDS rc log_from before key="${2%_install}"; shift
  STEP=$((STEP+1))
  rule "$name" "$STEP/$STEPS"
  before="$(state_of "$key")"
  # not `( ... ) || rc=$?`: bash ignores set -e inside anything on the left of ||
  set +e
  if (( VERBOSE )); then
    ( set -Eeuo pipefail; "$@" )
    rc=$?
  else
    printf '\n=== %s\n' "$name" >> "$LOG"
    log_from=$(( $(wc -l < "$LOG") + 1 ))
    start_spinner
    ( IN_STEP=1; set -Eeuo pipefail; "$@" ) 3>&1 >> "$LOG" 2>&1
    rc=$?
    stop_spinner
    if (( rc != 0 )); then
      echo "  last lines of the output:"
      tail -n "+$log_from" "$LOG" | sed 's/\r$//; s/.*\r//' | tail -n 20 | sed 's/^/    /'
    fi
  fi
  set -e
  if (( rc != 0 )); then
    warn "$name did not finish (exit $rc). The rest continues; run the script again later."
    FAILED_STEPS+=("$name")
  else
    note "took $(duration $((SECONDS - start)))"
  fi
  if ! add_changes "$before" "$(state_of "$key")" && (( rc == 0 )); then UNCHANGED=$((UNCHANGED+1)); fi
}

# Replace our marked block in a file. Everything outside the markers is left alone.
write_block() {
  local file="$1" content="$2" tmp
  touch "$file"
  tmp="$(mktemp)"
  awk -v s="$MANAGED_START" -v e="$MANAGED_END" '
    $0 == s { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip { print }
  ' "$file" > "$tmp"
  sed -i -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$tmp"   # trim trailing blank lines
  { cat "$tmp"; [[ -s "$tmp" ]] && echo; echo "$MANAGED_START"; printf '%s\n' "$content"; echo "$MANAGED_END"; } > "$file"
  rm -f "$tmp"
}

# curl, but tries again if the network hiccups.
fetch() { curl -fsSL --retry 3 --retry-all-errors --connect-timeout 15 "$@"; }
apt_get() { sudo apt-get -o Acquire::Retries=3 "$@"; }

# Download a file and check its sha256.
fetch_verified() {
  local url="$1" out="$2" sha="$3"
  [[ -n "$sha" ]] || { warn "no checksum found for $url"; return 1; }
  fetch "$url" -o "$out"
  echo "$sha  $out" | sha256sum --check --status || { warn "checksum mismatch for $url"; return 1; }
}

# Like curl | bash, but never runs a half-downloaded script.
run_installer() {
  local url="$1" tmp rc=0; shift
  tmp="$(mktemp)"
  fetch --proto '=https' --tlsv1.2 "$url" -o "$tmp" || { rm -f "$tmp"; return 1; }
  bash "$tmp" "$@" || rc=$?
  rm -f "$tmp"
  return "$rc"
}

# gh_latest_tag derailed/k9s -> v0.50.1
# (follows the releases/latest link, because the API allows 60 requests an hour per IP)
gh_latest_tag() {
  local url; url="$(fetch -I -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest")"
  [[ "$url" == */tag/* ]] || { warn "couldn't find the latest release of $1"; return 1; }
  echo "${url##*/}"
}

# ===========================================================================
# Base: always set up
# ===========================================================================

# Print wsl.conf with systemd=true under [boot]. Adds [boot] if it's missing.
wsl_conf_with_systemd() {
  awk '
    /^[[:space:]]*\[/ {
      in_boot = ($0 ~ /^[[:space:]]*\[boot\][[:space:]]*$/)
      print
      if (in_boot && !done) { print "systemd=true"; done = 1 }
      next
    }
    in_boot && /^[[:space:]]*systemd[[:space:]]*=/ { next }
    { print }
    END { if (!done) { if (NR > 0) print ""; print "[boot]"; print "systemd=true" } }
  '
}

systemd_install() {
  local current="" wanted
  if [[ -f /etc/wsl.conf ]]; then
    current="$(cat /etc/wsl.conf)"
    wanted="$(wsl_conf_with_systemd < /etc/wsl.conf)"
  else
    wanted="$(wsl_conf_with_systemd < /dev/null)"
  fi
  if [[ "$current" != "$wanted" ]]; then
    printf '%s\n' "$wanted" | sudo tee /etc/wsl.conf >/dev/null
    note "set systemd=true in /etc/wsl.conf"
  fi
  if systemd_running; then ok "systemd is running"
  else warn "systemd is on in /etc/wsl.conf; it starts after 'wsl --shutdown' (Docker needs it)"
  fi
}
systemd_check() {
  local kernel; kernel="$(uname -r)"
  if [[ "$kernel" == *WSL2* || "$kernel" == *microsoft-standard* ]]; then report PASS "WSL 2" "$kernel"
  elif grep -qi microsoft /proc/version 2>/dev/null; then report WARN "WSL 2" "looks like WSL 1; run 'wsl --set-version Ubuntu 2' in PowerShell"
  else report WARN "WSL" "not running under WSL"
  fi
  if systemd_running; then report PASS "systemd"
  else report FAIL "systemd" "not running; run 'wsl --shutdown' in PowerShell and reopen Ubuntu"
  fi
}

apt_install() {
  apt_get update -y
  apt_get upgrade -y
  local available=() missing=() p
  for p in "${APT[@]}"; do
    if apt-cache show "$p" >/dev/null 2>&1; then available+=("$p"); else missing+=("$p"); fi
  done
  apt_get install -y --no-install-recommends "${available[@]}"
  ok "apt packages installed (${#available[@]})"
  if (( ${#missing[@]} )); then note "not available in this Ubuntu release, skipped: ${missing[*]}"; fi

  # Ubuntu calls these batcat and fdfind
  [[ -x /usr/bin/batcat && ! -e "$HOME/.local/bin/bat" ]] && ln -s /usr/bin/batcat "$HOME/.local/bin/bat"
  [[ -x /usr/bin/fdfind && ! -e "$HOME/.local/bin/fd"  ]] && ln -s /usr/bin/fdfind "$HOME/.local/bin/fd"

  # wslu isn't packaged anymore, so make a tiny wslview that hands off to explorer.exe
  # (older copies of ours get replaced, anyone else's is left alone)
  local shim="$HOME/.local/bin/wslview"
  if [[ ! -x /usr/bin/wslview ]] &&
     { [[ ! -e "$shim" ]] || { grep -q 'stand-in for wslu wslview' "$shim" && ! grep -q 'shim 1.2' "$shim"; }; }; then
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/sh' '# Opens a URL or file with Windows (stand-in for wslu wslview).' \
      '[ "$1" = "--version" ] && { echo "wslview shim 1.2"; exit 0; }' \
      '# explorer.exe opens a File Explorer window if the link is very long (some logins)' \
      'case "$1" in' \
      '  http://*|https://*) exec /mnt/c/Windows/System32/rundll32.exe url.dll,FileProtocolHandler "$1" ;;' \
      'esac' \
      '/mnt/c/Windows/explorer.exe "$@"' \
      'exit 0   # explorer.exe exits 1 even when it works' > "$shim"
    chmod +x "$shim"
    note "wslview stand-in written (~/.local/bin/wslview)"
  fi
  return 0
}
apt_check() {
  local pkg status
  for pkg in "${APT[@]}"; do
    status="$(dpkg-query -W -f='${db:Status-Abbrev} ${Version}' "$pkg" 2>/dev/null)"
    if [[ "$status" == ii* ]]; then report PASS "$pkg" "${status##* }"
    elif have "$pkg"; then report PASS "$pkg" "installed outside apt"
    elif ! apt-cache show "$pkg" >/dev/null 2>&1; then report WARN "$pkg" "not available in this Ubuntu release"
    else report FAIL "$pkg" "not installed; rerun provision.sh"
    fi
  done
  check_cmd "bat" bat
  check_cmd "fd" fd
  check_cmd "wslview (open links)" wslview --version
  if [[ "${BROWSER:-}" == "wslview" ]]; then report PASS "BROWSER" "wslview"
  else report WARN "BROWSER" "not set to wslview; rerun provision.sh, then open a new terminal"
  fi
}

git_install() {
  git config --global user.name  "$GIT_NAME"
  git config --global user.email "$GIT_EMAIL"
  git config --global init.defaultBranch main
  git config --global pull.rebase false
  git config --global push.autoSetupRemote true
  git config --global fetch.prune true
  git config --global core.autocrlf input
  git config --global merge.conflictStyle zdiff3
  if have delta; then
    git config --global core.pager delta
    git config --global interactive.diffFilter "delta --color-only"
    git config --global delta.navigate true
    git config --global delta.line-numbers true
  fi
  ok "git configured for $GIT_NAME"
}
git_check() {
  local name email
  name="$(git config --global user.name 2>/dev/null)"
  email="$(git config --global user.email 2>/dev/null)"
  if [[ -n "$name"  ]]; then report PASS "git user.name"  "$name";  else report FAIL "git user.name"  "not set"; fi
  if [[ -n "$email" ]]; then report PASS "git user.email" "$email"; else report FAIL "git user.email" "not set"; fi
  if [[ "$(git config --global init.defaultBranch)" == "main" ]]; then report PASS "default branch" "main"
  else report WARN "default branch" "not 'main'"
  fi
  if [[ "$(git config --global core.pager)" == "delta" ]]; then report PASS "git pager" "delta"
  else report WARN "git pager" "delta not set as pager"
  fi
}

# Is there a Host entry for exactly github.com? (github.com-work doesn't count)
ssh_config_has_github() {
  [[ -f "$HOME/.ssh/config" ]] &&
    grep -Eiq '^[[:space:]]*Host[[:space:]]+([^#]*[[:space:]])?github\.com([[:space:]]|#|$)' "$HOME/.ssh/config"
}

ssh_install() {
  mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
  if (( MAKE_SSH_KEY )) && [[ ! -f "$SSH_KEY" ]]; then
    ssh-keygen -t ed25519 -C "$GIT_EMAIL" -f "$SSH_KEY" -N "$SSH_PASSPHRASE" -q
    ok "created $(tilde "$SSH_KEY")"
  fi
  # Host keys from GitHub's API (works when port 22 is blocked), keyscan as backup
  if ! ssh-keygen -F github.com >/dev/null 2>&1; then
    local keys
    keys="$(fetch https://api.github.com/meta 2>/dev/null | jq -r '.ssh_keys[]? | "github.com " + .' 2>/dev/null || true)"
    [[ -n "$keys" ]] || keys="$(ssh-keyscan -T 10 github.com 2>/dev/null || true)"
    if [[ -n "$keys" ]]; then
      printf '%s\n' "$keys" >> "$HOME/.ssh/known_hosts"
      chmod 600 "$HOME/.ssh/known_hosts"
      ok "GitHub host keys added to ~/.ssh/known_hosts"
    else
      warn "could not fetch GitHub's host keys; ssh will ask you to confirm on first connect"
    fi
  fi
  if ssh_config_has_github; then
    note "~/.ssh/config already has a github.com entry; left as it is"
  else
    printf '\nHost github.com\n  User git\n  IdentityFile %s\n  AddKeysToAgent yes\n' "$(tilde "$SSH_KEY")" >> "$HOME/.ssh/config"
    chmod 600 "$HOME/.ssh/config"
    ok "added github.com to ~/.ssh/config"
  fi
}
ssh_check() {
  local label perms out
  label="$(tilde "$SSH_KEY")"
  if [[ -f "$SSH_KEY" ]]; then
    perms="$(stat -c %a "$SSH_KEY")"
    if [[ "$perms" == "600" ]]; then report PASS "SSH key" "$label"
    else report WARN "SSH key" "permissions are $perms; run: chmod 600 $label"
    fi
  else
    report FAIL "SSH key" "$label missing"
  fi
  out="$(ssh -T -o BatchMode=yes -o ConnectTimeout=10 git@github.com 2>&1 || true)"
  if [[ "$out" == *"successfully authenticated"* ]]; then report PASS "GitHub SSH" "$(grep -oE 'Hi [^!]+' <<<"$out")"
  elif [[ "$out" == *"passphrase"* || "$out" == *"Permission denied"* ]]; then
    report FAIL "GitHub SSH" "key not accepted; add $label.pub at github.com/settings/ssh/new"
  else report WARN "GitHub SSH" "could not check: ${out%%$'\n'*}"
  fi
}

shell_install() {
  mkdir -p "$CODE_DIR"

  # same dirs as PATH_DIRS above
  local d zsh_path=""
  for d in "${PATH_DIRS[@]}"; do zsh_path+=" \"${d/#$HOME/\$HOME}\""; done
  write_block "$HOME/.zshenv" "
typeset -U path PATH
path=(${zsh_path# } \$path)
export PATH
export BROWSER=wslview   # open links in the Windows browser"

  # interactive shells
  write_block "$HOME/.zshrc" '
# history
HISTFILE=~/.zsh_history
HISTSIZE=50000
SAVEHIST=50000
setopt SHARE_HISTORY HIST_IGNORE_ALL_DUPS HIST_REDUCE_BLANKS INTERACTIVE_COMMENTS AUTO_CD
bindkey -e

# completion
autoload -Uz compinit && compinit
zstyle ":completion:*" matcher-list "m:{a-z}={A-Z}"
zstyle ":completion:*" menu select

# tools
command -v fnm     >/dev/null && eval "$(fnm env --use-on-cd --version-file-strategy=recursive --shell zsh)"
command -v direnv  >/dev/null && eval "$(direnv hook zsh)"
command -v zoxide  >/dev/null && eval "$(zoxide init zsh)"
command -v fzf     >/dev/null && fzf --zsh >/dev/null 2>&1 && source <(fzf --zsh)
command -v uv      >/dev/null && eval "$(uv generate-shell-completion zsh)"
command -v kubectl >/dev/null && source <(kubectl completion zsh) && compdef k=kubectl

# aliases
alias ls="eza --icons --group-directories-first"
alias ll="eza -l --icons --git --group-directories-first"
alias la="eza -la --icons --git --group-directories-first"
alias lt="eza --tree --level=2 --icons"
alias cat="bat --paging=never"
alias lg="lazygit"
alias k="kubectl"
alias open="wslview"

# prompt
command -v oh-my-posh >/dev/null && eval "$(oh-my-posh init zsh --config ~/.config/ohmyposh/theme.omp.json)"

# plugins (syntax highlighting must be last)
[[ -f /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh ]] && source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
[[ -f /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]] && source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh'

  if [[ "$(login_shell)" != "$(command -v zsh)" ]]; then
    sudo chsh -s "$(command -v zsh)" "$USER"
    note "default shell changed to zsh"
  fi
  ok "shell config written (~/.zshenv, ~/.zshrc), $(tilde "$CODE_DIR") created"
}
shell_check() {
  local shell_now zerr f
  shell_now="$(login_shell)"
  if [[ "$shell_now" == *zsh ]]; then report PASS "default shell" "$shell_now"
  else report FAIL "default shell" "is $shell_now; rerun provision.sh"
  fi
  for f in .zshrc .zshenv; do
    if grep -qxF "$MANAGED_START" "$HOME/$f" 2>/dev/null; then report PASS "~/$f"
    else report FAIL "~/$f" "managed block missing"
    fi
  done
  if have zsh; then
    # zsh with no tty complains about zle; harmless
    zerr="$(zsh -ic 'exit' 2>&1 >/dev/null | grep -v "can't change option: zle")"
    if [[ -z "$zerr" ]]; then report PASS "zsh starts cleanly"
    else report WARN "zsh starts cleanly" "startup printed: ${zerr%%$'\n'*}"
    fi
  fi
  if [[ -d "$CODE_DIR" ]]; then report PASS "$(tilde "$CODE_DIR")"
  else report WARN "$(tilde "$CODE_DIR")" "missing; mkdir -p $(tilde "$CODE_DIR")"
  fi
}

# ===========================================================================
# Tools: the ones listed in TOOLS in config.sh
# ===========================================================================

ohmyposh_install() {
  if have oh-my-posh; then oh-my-posh upgrade --force >/dev/null 2>&1 || true
  else run_installer https://ohmyposh.dev/install.sh -d "$HOME/.local/bin"
  fi
  mkdir -p "$HOME/.config/ohmyposh"
  if [[ ! -f "$HOME/.config/ohmyposh/theme.omp.json" ]]; then
    fetch "$POSH_THEME_URL" -o "$HOME/.config/ohmyposh/theme.omp.json"
  fi
  ok "oh-my-posh $(oh-my-posh version) (theme: ~/.config/ohmyposh/theme.omp.json)"
}
ohmyposh_check() {
  check_cmd "oh-my-posh" oh-my-posh version
  if [[ -f "$HOME/.config/ohmyposh/theme.omp.json" ]]; then report PASS "oh-my-posh theme" "~/.config/ohmyposh/theme.omp.json"
  else report FAIL "oh-my-posh theme" "~/.config/ohmyposh/theme.omp.json missing"
  fi
}

python_install() {
  if have uv; then uv self update >/dev/null 2>&1 || true
  else
    export UV_NO_MODIFY_PATH=1   # .zshenv handles PATH
    run_installer https://astral.sh/uv/install.sh
  fi
  uv python install --default "$PYTHON_VERSION" 2>/dev/null || uv python install "$PYTHON_VERSION"
  local py; py="$(uv python find "$PYTHON_VERSION" --no-project)"
  ok "uv $(uv --version | awk '{print $2}'), Python $("$py" --version | awk '{print $2}')"
}
python_check() {
  check_cmd "uv" uv
  have uv || return 0
  local py; py="$(uv python find "$PYTHON_VERSION" --no-project 2>/dev/null)"
  if [[ -n "$py" ]]; then report PASS "Python $PYTHON_VERSION" "$("$py" --version 2>&1 | awk '{print $2}')"
  else report FAIL "Python $PYTHON_VERSION" "not installed; run: uv python install $PYTHON_VERSION"
  fi
}

node_install() {
  if ! have fnm; then
    run_installer https://fnm.vercel.app/install --install-dir "$HOME/.local/share/fnm" --skip-shell
  fi
  eval "$(fnm env --shell bash)"
  fnm install --lts
  fnm default lts-latest
  fnm use lts-latest >/dev/null
  npm install -g pnpm@latest >/dev/null
  ok "fnm $(fnm --version | awk '{print $2}'), Node $(node --version), npm $(npm --version), pnpm $(pnpm --version)"
}
node_check() {
  check_cmd "fnm" fnm
  if have fnm; then eval "$(fnm env --shell bash)"; fnm use default >/dev/null 2>&1; fi
  check_cmd "node" node
  check_cmd "npm" npm
  check_cmd "pnpm" pnpm
}

go_install() {
  local latest current="" file tmp sha
  latest="$(fetch 'https://go.dev/VERSION?m=text' | sed -n 1p)"
  [[ -x /usr/local/go/bin/go ]] && current="$(/usr/local/go/bin/go version | awk '{print $3}')"
  if [[ "$current" == "$latest" ]]; then ok "Go ${latest#go} (already latest)"; return; fi
  file="${latest}.linux-${ARCH}.tar.gz"
  tmp="$(mktemp -d)"
  sha="$(fetch 'https://go.dev/dl/?mode=json' | jq -r --arg f "$file" '.[].files[] | select(.filename == $f) | .sha256')"
  fetch_verified "https://go.dev/dl/$file" "$tmp/$file" "$sha"
  sudo rm -rf /usr/local/go
  sudo tar -C /usr/local -xzf "$tmp/$file"
  rm -rf "$tmp"
  ok "Go ${latest#go} installed in /usr/local/go"
}
go_check() { check_cmd "go" go version; }

docker_install() {
  if ! have docker; then
    local repo="https://download.docker.com/linux/ubuntu"
    if curl -fsI "$repo/dists/$VERSION_CODENAME/Release" >/dev/null 2>&1; then
      sudo install -m 0755 -d /etc/apt/keyrings
      fetch "$repo/gpg" | sudo tee /etc/apt/keyrings/docker.asc >/dev/null
      sudo chmod a+r /etc/apt/keyrings/docker.asc
      echo "deb [arch=$ARCH signed-by=/etc/apt/keyrings/docker.asc] $repo $VERSION_CODENAME stable" \
        | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
      apt_get update -y
      apt_get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
      note "Docker from Docker's own repository"
    else
      note "Docker's repository has no '$VERSION_CODENAME' yet; using Ubuntu's docker.io package"
      apt_get install -y docker.io docker-buildx docker-compose-v2
    fi
  fi
  if ! docker_group_listed; then
    sudo usermod -aG docker "$USER"
    note "added $USER to the docker group (takes effect in a new session)"
  fi
  if systemd_running; then sudo systemctl enable --now docker >/dev/null 2>&1 || true; fi
  ok "$(docker --version)"

  # lazydocker (names its files x86_64 where everyone else says amd64)
  local tag current="" file base tmp sha
  tag="$(gh_latest_tag jesseduffield/lazydocker)"
  have lazydocker && current="v$(lazydocker --version | awk '/^Version/ {print $2}')"
  if [[ "$current" == "$tag" ]]; then ok "lazydocker $tag (already latest)"
  else
    file="lazydocker_${tag#v}_Linux_${ARCH/amd64/x86_64}.tar.gz"
    base="https://github.com/jesseduffield/lazydocker/releases/download/$tag"
    tmp="$(mktemp -d)"
    sha="$(fetch "$base/checksums.txt" | awk -v f="$file" '$2 == f { print $1 }')"
    fetch_verified "$base/$file" "$tmp/$file" "$sha"
    tar -xzf "$tmp/$file" -C "$tmp" lazydocker
    sudo install -m 0755 "$tmp/lazydocker" /usr/local/bin/lazydocker
    rm -rf "$tmp"
    ok "lazydocker $tag"
  fi
}
docker_check() {
  check_cmd "docker" docker
  have docker || return 0
  if docker compose version >/dev/null 2>&1; then report PASS "docker compose" "$(version_of docker compose version)"
  else report WARN "docker compose" "plugin not found"
  fi
  if docker_group_active; then report PASS "docker group"
  elif docker_group_listed; then report WARN "docker group" "added but not active; run 'wsl --shutdown' and reopen Ubuntu"
  else report FAIL "docker group" "$USER is not in it; rerun provision.sh"
  fi
  if docker info >/dev/null 2>&1; then report PASS "docker daemon" "running, usable without sudo"
  else report FAIL "docker daemon" "not reachable; try: sudo systemctl start docker"
  fi
  check_cmd "lazydocker" lazydocker --version
}

k8s_install() {
  local latest current="" url tmp tag file base sha

  # kubectl
  latest="$(fetch https://dl.k8s.io/release/stable.txt)"
  have kubectl && current="$(kubectl version --client -o json 2>/dev/null | jq -r .clientVersion.gitVersion)"
  if [[ "$current" == "$latest" ]]; then ok "kubectl $latest (already latest)"
  else
    url="https://dl.k8s.io/release/$latest/bin/linux/$ARCH/kubectl"
    tmp="$(mktemp -d)"
    fetch_verified "$url" "$tmp/kubectl" "$(fetch "$url.sha256")"
    sudo install -m 0755 "$tmp/kubectl" /usr/local/bin/kubectl
    rm -rf "$tmp"
    ok "kubectl $latest"
  fi

  # k9s
  tag="$(gh_latest_tag derailed/k9s)"; current=""
  have k9s && current="$(k9s version --short 2>/dev/null | awk '/Version/ {print $2}')"
  if [[ "$current" == "$tag" ]]; then ok "k9s $tag (already latest)"
  else
    file="k9s_linux_${ARCH}.deb"
    base="https://github.com/derailed/k9s/releases/download/$tag"
    tmp="$(mktemp -d)"
    sha="$(fetch "$base/checksums.sha256" | awk -v f="$file" '$2 == f { print $1 }')"
    fetch_verified "$base/$file" "$tmp/$file" "$sha"
    chmod 755 "$tmp"; chmod 644 "$tmp/$file"   # so apt's _apt user can read it
    apt_get install -y "$tmp/$file"
    rm -rf "$tmp"
    ok "k9s $tag"
  fi

  # minikube (no version file, so compare against the latest binary's hash)
  url="https://storage.googleapis.com/minikube/releases/latest/minikube-linux-$ARCH"
  sha="$(fetch "$url.sha256")"
  if have minikube && echo "$sha  $(command -v minikube)" | sha256sum --check --status; then
    ok "minikube $(minikube version --short) (already latest)"
  else
    tmp="$(mktemp -d)"
    fetch_verified "$url" "$tmp/minikube" "$sha"
    sudo install -m 0755 "$tmp/minikube" /usr/local/bin/minikube
    rm -rf "$tmp"
    ok "minikube $(minikube version --short)"
  fi
  if have docker; then
    minikube config set driver docker >/dev/null
    note "minikube driver set to docker (start a cluster with: minikube start)"
  else
    note "docker isn't installed; choose a minikube driver yourself"
  fi
}
k8s_check() {
  check_cmd "kubectl" kubectl version --client
  check_cmd "k9s" k9s version --short
  check_cmd "minikube" minikube version --short
  if have minikube && have docker; then
    local drv; drv="$(minikube config get driver 2>/dev/null)"
    if [[ "$drv" == "docker" ]]; then report PASS "minikube driver" "docker"
    else report WARN "minikube driver" "is '${drv:-unset}'; run: minikube config set driver docker"
    fi
  fi
}

# From GitHub's apt repo; Ubuntu's gh package lags well behind.
gh_install() {
  local key=/etc/apt/keyrings/githubcli-archive-keyring.gpg
  local list=/etc/apt/sources.list.d/github-cli.list
  if [[ ! -f "$list" ]]; then
    sudo install -m 0755 -d /etc/apt/keyrings
    fetch https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo tee "$key" >/dev/null
    sudo chmod go+r "$key"
    echo "deb [arch=$ARCH signed-by=$key] https://cli.github.com/packages stable main" | sudo tee "$list" >/dev/null
    apt_get update -y
  fi
  apt_get install -y gh
  ok "$(gh --version | head -n1)"
}
gh_check() {
  check_cmd "GitHub CLI" gh
  have gh || return 0
  if gh auth status >/dev/null 2>&1; then report PASS "gh login" "logged in"
  else report WARN "gh login" "not logged in; run: gh auth login"
  fi
}

claude_install() {
  if have claude; then claude update >/dev/null 2>&1 || true
  else run_installer https://claude.ai/install.sh
  fi
  ok "Claude Code $(claude --version 2>/dev/null | head -n1)"
}
claude_check() { check_cmd "Claude Code" claude; }

# ===========================================================================
# --check
# ===========================================================================
if [[ "$MODE" == check ]]; then
  printf '%sChecking %s%s (v%s)\n' "$C_BOLD" "$USER" "$C_OFF" "$SCRIPT_VERSION"
  if step_on systemd; then heading "WSL";          systemd_check; fi
  if step_on apt;     then heading "apt packages"; apt_check; fi
  if step_on shell;   then heading "Shell";        shell_check; fi
  skipped=()
  for t in "${ALL_TOOLS[@]}"; do
    if step_on "$t"; then heading "${TITLE[$t]}"; "${t}_check"; else skipped+=("$t"); fi
  done
  if step_on git;     then heading "Git";          git_check; fi
  if step_on ssh;     then heading "SSH";          ssh_check; fi

  echo
  if (( ${#skipped[@]} && ! ${#ONLY[@]} )); then note "not in TOOLS, not checked: ${skipped[*]}"; fi
  if (( FAILS + WARNS )); then
    rule "Needs attention"
    printf '%s\n' "${FAIL_LINES[@]}" "${WARN_LINES[@]}" | sed '/^$/d'
    echo
  fi
  printf '%s%d passed%s, %s%d warnings%s, %s%d failed%s\n' \
    "$C_GREEN" "$PASSES" "$C_OFF" "$C_YELLOW" "$WARNS" "$C_OFF" "$C_RED" "$FAILS" "$C_OFF"
  if (( FAILS )); then echo "Rerun provision.sh to fix most failures, then check again."; exit 1; fi
  exit 0
fi

# ===========================================================================
# Install
# ===========================================================================
set -Ee

# --- preflight ---
if (( EUID == 0 )); then
  echo "Run this as your normal user, not root (it uses sudo where needed)." >&2
  exit 1
fi
if ! grep -qi microsoft /proc/version 2>/dev/null; then
  warn "This does not look like WSL. Continuing anyway."
fi
ARCH="$(dpkg --print-architecture)"   # amd64 or arm64
case "$ARCH" in amd64|arm64) ;; *) echo "Unsupported architecture: $ARCH" >&2; exit 1 ;; esac
# shellcheck disable=SC1091
. /etc/os-release
if ! step_on apt && ! { have curl && have jq; }; then
  echo "curl and jq are missing. Run the full script once first, or add apt: --only apt,${ONLY[0]}" >&2
  exit 1
fi
export DEBIAN_FRONTEND=noninteractive
mkdir -p "$HOME/.local/bin"

# --- questions ---
if [[ -n "${BANNER:-}" ]]; then printf '\n%s%s%s\n' "$C_BLUE" "$BANNER" "$C_OFF"; fi
printf '\n  %s%s%s · %s · %s · v%s\n\n' "$C_BOLD" "$USER" "$C_OFF" "$PRETTY_NAME" "$ARCH" "$SCRIPT_VERSION"

info "sudo password (asked once, kept alive while the script runs)"
sudo -v
( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) 2>/dev/null &
SUDO_KEEPALIVE_PID=$!
trap 'stop_spinner; kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true' EXIT

ask() {  # ask "Prompt" "default" -> echoes the answer
  local prompt="$1" def="${2:-}" ans
  if [[ -n "$def" ]]; then read -rp "$prompt [$def]: " ans; else read -rp "$prompt: " ans; fi
  echo "${ans:-$def}"
}
ask_yes() {  # ask_yes "Prompt" "Y|N"
  local prompt="$1" def="${2:-Y}" ans
  read -rp "$prompt [$([[ $def == Y ]] && echo Y/n || echo y/N)]: " ans
  ans="${ans:-$def}"
  [[ "$ans" =~ ^[Yy] ]]
}
email_ok() { [[ "$1" =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]]; }

if ! step_on git && ! step_on ssh; then
  :   # nothing needs it
elif [[ -n "$GIT_NAME" && -n "$GIT_EMAIL" ]]; then
  email_ok "$GIT_EMAIL" || { echo "config.sh: GIT_EMAIL doesn't look like an email: $GIT_EMAIL" >&2; exit 1; }
  info "Git identity from config: $GIT_NAME <$GIT_EMAIL>"
else
  echo
  info "Git identity (used for your commits; Enter keeps the value shown)"
  while [[ -z "$GIT_NAME" ]]; do GIT_NAME="$(ask "  Full name" "$(git config --global user.name 2>/dev/null || true)")"; done
  until email_ok "$GIT_EMAIL"; do
    GIT_EMAIL="$(ask "  Email (your GitHub email or its noreply address)" "$(git config --global user.email 2>/dev/null || true)")"
  done
fi

MAKE_SSH_KEY=0
SSH_PASSPHRASE=""
if ! step_on ssh; then
  :
elif [[ -f "$SSH_KEY" ]]; then
  info "SSH key: $(tilde "$SSH_KEY") already exists, keeping it"
else
  echo
  info "SSH key for GitHub"
  if ask_yes "  Create an SSH key now?" Y; then
    MAKE_SSH_KEY=1
    while true; do
      read -rsp "  Passphrase (Enter for none): " SSH_PASSPHRASE; echo
      [[ -z "$SSH_PASSPHRASE" ]] && break
      read -rsp "  Same passphrase again: " p2; echo
      [[ "$SSH_PASSPHRASE" == "$p2" ]] && break
      warn "  They did not match, try again."
    done
    unset p2
  fi
fi

echo
info "That is everything. Installing now; this takes a while and needs no input."

# --- steps ---
if (( ! VERBOSE )); then
  mkdir -p "${LOG%/*}"
  # keep the last 5: provision.log, then .1 (newest) to .4
  for i in 3 2 1; do if [[ -f "$LOG.$i" ]]; then mv "$LOG.$i" "$LOG.$((i+1))"; fi; done
  if [[ -f "$LOG" ]]; then mv "$LOG" "$LOG.1"; fi
  echo "provision.sh $SCRIPT_VERSION, $(date)" > "$LOG"
  note "full output: $(tilde "$LOG")"
fi
INSTALL_START=$SECONDS
if step_on systemd; then run_step "WSL: systemd"      systemd_install; fi
if step_on apt;     then run_step "Base system (apt)" apt_install; fi
skipped=()
for t in "${ALL_TOOLS[@]}"; do
  if step_on "$t"; then run_step "${TITLE[$t]}" "${t}_install"; else skipped+=("$t"); fi
done
if step_on git;   then run_step "Git config"         git_install; fi
if step_on ssh;   then run_step "SSH"                ssh_install; fi
if step_on shell; then run_step "Shell config (zsh)" shell_install; fi
if (( ${#skipped[@]} && ! ${#ONLY[@]} )); then echo; note "not in TOOLS, skipped: ${skipped[*]}"; fi

INSTALL_TIME="$(duration $((SECONDS - INSTALL_START)))"

# The steps ran in subshells, so work this out here.
NEEDS_RESTART=0
systemd_running || NEEDS_RESTART=1
if have docker && docker_group_listed && ! docker_group_active; then NEEDS_RESTART=1; fi
if [[ "$(login_shell)" == "$(command -v zsh)" && "${SHELL:-}" != *zsh ]]; then NEEDS_RESTART=1; fi

# --- add the ssh key to github ---
if step_on ssh && [[ -f "$SSH_KEY.pub" ]] && ! github_ssh_ok -o BatchMode=yes -o ConnectTimeout=10; then
  heading "Add your SSH key to GitHub"
  echo "  Your public key (safe to share):"
  echo
  cat "$SSH_KEY.pub"
  echo
  echo "  1. Copy the line above."
  echo "  2. On GitHub: Settings > SSH and GPG keys > New SSH key, paste it, save."
  if have wslview && ask_yes "  Open that GitHub page in your Windows browser now?" Y; then
    wslview "https://github.com/settings/ssh/new" >/dev/null 2>&1 || true
  fi
  read -rp "  Press Enter once you have added it (or type s to skip): " ans || ans="s"
  if [[ "${ans:-}" != "s" ]]; then
    if github_ssh_ok; then ok "GitHub accepts your SSH key"
    else warn "GitHub did not accept the key yet. Test later with: ssh -T git@github.com"
    fi
  fi
fi

# --- gh login ---
if step_on gh && have gh && ! gh auth status >/dev/null 2>&1; then
  heading "Log in to the GitHub CLI"
  if ask_yes "  Run 'gh auth login' now?" Y; then
    # the SSH key is handled above, so don't let gh upload another one
    BROWSER=wslview gh auth login --hostname github.com --git-protocol ssh --web --skip-ssh-key \
      || warn "gh login didn't finish. Try again later with: gh auth login"
  fi
fi

# --- summary ---
rule "Summary"
if (( ${#FAILED_STEPS[@]} )); then
  warn "These steps did not finish: ${FAILED_STEPS[*]}"
  warn "Fix the cause shown above (often a network hiccup) and run the script again."
  if (( ! VERBOSE )); then warn "Full output: $(tilde "$LOG")"; fi
else
  if (( STEPS == 1 )); then ok "Finished in $INSTALL_TIME."
  else ok "All $STEPS steps finished in $INSTALL_TIME."
  fi
fi
if (( ${#CHANGES[@]} )); then
  printf '\n  What changed:\n'
  printf '    %s\n' "${CHANGES[@]}"
  if (( UNCHANGED )); then note "no change in $UNCHANGED of $STEPS steps"; fi
elif (( ! ${#FAILED_STEPS[@]} )); then
  note "Nothing changed, it was all up to date."
fi
if (( NEEDS_RESTART )); then
  echo
  printf '%sOne more thing:%s close this window, run this in PowerShell, then reopen Ubuntu:\n' "$C_BOLD" "$C_OFF"
  echo "    wsl --shutdown"
  echo "  (turns on systemd/Docker, the docker group and zsh for your account)"
fi
echo
echo "Check everything with:  bash \"$DIR/provision.sh\" --check"
