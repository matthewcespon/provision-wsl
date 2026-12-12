#!/usr/bin/env bash
# shellcheck disable=SC2088  # ~ in messages is just text
# Sets up a fresh Ubuntu on WSL for dev work.
#   bash provision.sh

set -Eeuo pipefail

# shellcheck source=lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

info()  { printf '%s==>%s %s\n' "$C_BLUE" "$C_OFF" "$*"; }
ok()    { printf '%s  ok%s %s\n' "$C_GREEN" "$C_OFF" "$*"; }
note()  { printf '%s  ..%s %s\n' "$C_DIM" "$C_OFF" "$*"; }
warn()  { printf '%s  !!%s %s\n' "$C_YELLOW" "$C_OFF" "$*" >&2; }

FAILED_STEPS=()
NEEDS_RESTART=0

# Each step runs in a subshell so one failure doesn't stop the rest.
run_step() {
  local name="$1"; shift
  printf '\n%s%s%s\n' "$C_BOLD" "$name" "$C_OFF"
  set +e
  ( set -Eeuo pipefail; "$@" )
  local rc=$?
  set -e
  if (( rc != 0 )); then
    warn "$name did not finish (exit $rc). The rest continues; run the script again later."
    FAILED_STEPS+=("$name")
  fi
}

# Same, but skipped when the config flag is 0.
run_step_if() {
  local flag="$1" name="$2"
  if (( flag )); then
    shift; run_step "$@"
  else
    printf '\n%s%s%s\n' "$C_BOLD" "$name" "$C_OFF"
    note "skipped (turned off in config.sh)"
  fi
}

# Replace our marked block in a file. Everything outside the markers is left alone.
write_block() {
  local file="$1" content="$2"
  touch "$file"
  local tmp; tmp="$(mktemp)"
  awk -v s="$MANAGED_START" -v e="$MANAGED_END" '
    $0 == s { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip { print }
  ' "$file" > "$tmp"
  # trim trailing blank lines
  sed -i -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$tmp"
  { cat "$tmp"; [[ -s "$tmp" ]] && echo; echo "$MANAGED_START"; printf '%s\n' "$content"; echo "$MANAGED_END"; } > "$file"
  rm -f "$tmp"
}

# Download a file and check its sha256.
fetch_verified() {
  local url="$1" out="$2" sha="$3"
  [[ -n "$sha" ]] || { warn "no checksum found for $url"; return 1; }
  curl -fsSL "$url" -o "$out"
  echo "$sha  $out" | sha256sum --check --status || { warn "checksum mismatch for $url"; return 1; }
}

# Like curl | bash, but never runs a half-downloaded script.
run_installer() {
  local url="$1"; shift
  local tmp rc=0
  tmp="$(mktemp)"
  curl --proto '=https' --tlsv1.2 -fsSL "$url" -o "$tmp" || { rm -f "$tmp"; return 1; }
  bash "$tmp" "$@" || rc=$?
  rm -f "$tmp"
  return "$rc"
}

# gh_latest_tag derailed/k9s -> v0.50.1
gh_latest_tag() {
  curl -fsSL "https://api.github.com/repos/$1/releases/latest" | jq -r .tag_name
}

# --- preflight ---
if (( EUID == 0 )); then
  echo "Run this as your normal user, not root (it uses sudo where needed)." >&2
  exit 1
fi
if ! grep -qi microsoft /proc/version 2>/dev/null; then
  warn "This does not look like WSL. Continuing anyway."
fi

ARCH="$(dpkg --print-architecture)"   # amd64 or arm64
case "$ARCH" in
  amd64) ARCH_ALT="x86_64" ;;
  arm64) ARCH_ALT="arm64" ;;
  *) echo "Unsupported architecture: $ARCH" >&2; exit 1 ;;
esac
# shellcheck disable=SC1091
. /etc/os-release
export DEBIAN_FRONTEND=noninteractive

mkdir -p "$HOME/.local/bin"

# --- questions ---
printf '%sWSL provisioning for %s (%s, %s)%s\n\n' "$C_BOLD" "$USER" "$PRETTY_NAME" "$ARCH" "$C_OFF"

info "sudo password (asked once, kept alive while the script runs)"
sudo -v
( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) 2>/dev/null &
SUDO_KEEPALIVE_PID=$!
trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true' EXIT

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

echo
info "Git identity (used for your commits; Enter keeps the value shown)"
GIT_NAME=""; GIT_EMAIL=""
while [[ -z "$GIT_NAME" ]];  do GIT_NAME="$(ask "  Full name" "$(git config --global user.name 2>/dev/null || true)")"; done
while [[ ! "$GIT_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]]; do
  GIT_EMAIL="$(ask "  Email (use your GitHub email or its noreply address)" "$(git config --global user.email 2>/dev/null || true)")"
done

echo
MAKE_SSH_KEY=0
SSH_PASSPHRASE=""
if [[ -f "$SSH_KEY" ]]; then
  info "SSH key: $(tilde "$SSH_KEY") already exists, keeping it"
else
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
    END {
      if (!done) {
        if (NR > 0) print ""
        print "[boot]"
        print "systemd=true"
      }
    }
  '
}

step_wsl_systemd() {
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
  if systemd_running; then
    ok "systemd is running"
  else
    warn "systemd is on in /etc/wsl.conf; it starts after 'wsl --shutdown' (Docker needs it)"
  fi
}

step_apt_base() {
  sudo apt-get update -y
  sudo apt-get upgrade -y
  local available=() missing=() p
  for p in "${APT_PACKAGES[@]}"; do
    if apt-cache show "$p" >/dev/null 2>&1; then available+=("$p"); else missing+=("$p"); fi
  done
  sudo apt-get install -y --no-install-recommends "${available[@]}"
  ok "apt packages installed (${#available[@]})"
  if (( ${#missing[@]} )); then note "not in apt, installed another way below if needed: ${missing[*]}"; fi

  # Ubuntu calls these batcat and fdfind
  [[ -x /usr/bin/batcat && ! -e "$HOME/.local/bin/bat" ]] && ln -s /usr/bin/batcat "$HOME/.local/bin/bat"
  [[ -x /usr/bin/fdfind && ! -e "$HOME/.local/bin/fd"  ]] && ln -s /usr/bin/fdfind "$HOME/.local/bin/fd"

  # wslu isn't packaged anymore, so make a tiny wslview that hands off to explorer.exe
  # (older copies of ours get replaced, anyone else's is left alone)
  local shim="$HOME/.local/bin/wslview"
  if [[ ! -x /usr/bin/wslview ]] &&
     { [[ ! -e "$shim" ]] || { grep -q 'stand-in for wslu wslview' "$shim" && ! grep -q 'shim 1.1' "$shim"; }; }; then
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/sh' '# Opens a URL or file with Windows (stand-in for wslu wslview).' \
      '[ "$1" = "--version" ] && { echo "wslview shim 1.1"; exit 0; }' \
      '/mnt/c/Windows/explorer.exe "$@"' \
      'exit 0   # explorer.exe exits 1 even when it works' > "$shim"
    chmod +x "$shim"
    note "wslview stand-in written (~/.local/bin/wslview -> explorer.exe)"
  fi
  return 0
}

step_lazygit_fallback() {
  if have lazygit; then ok "lazygit $(lazygit --version | grep -o 'version=[^,]*' | cut -d= -f2)"; return; fi
  local tag ver tmp
  tag="$(gh_latest_tag jesseduffield/lazygit)"; ver="${tag#v}"
  tmp="$(mktemp -d)"
  local file="lazygit_${ver}_Linux_${ARCH_ALT}.tar.gz"
  local base="https://github.com/jesseduffield/lazygit/releases/download/$tag"
  local sha; sha="$(curl -fsSL "$base/checksums.txt" | awk -v f="$file" '$2 == f { print $1 }')"
  fetch_verified "$base/$file" "$tmp/$file" "$sha"
  tar -xzf "$tmp/$file" -C "$tmp" lazygit
  install -m 0755 "$tmp/lazygit" "$HOME/.local/bin/lazygit"
  rm -rf "$tmp"
  ok "lazygit $ver (from GitHub release)"
}

step_oh_my_posh() {
  if have oh-my-posh; then
    oh-my-posh upgrade --force >/dev/null 2>&1 || true
  else
    run_installer https://ohmyposh.dev/install.sh -d "$HOME/.local/bin"
  fi
  mkdir -p "$HOME/.config/ohmyposh"
  if [[ ! -f "$HOME/.config/ohmyposh/theme.omp.json" ]]; then
    curl -fsSL "$POSH_THEME_URL" -o "$HOME/.config/ohmyposh/theme.omp.json"
  fi
  ok "oh-my-posh $(oh-my-posh version) (theme: ~/.config/ohmyposh/theme.omp.json)"
}

step_python() {
  if have uv; then
    uv self update >/dev/null 2>&1 || true
  else
    export UV_NO_MODIFY_PATH=1   # .zshenv handles PATH
    run_installer https://astral.sh/uv/install.sh
  fi
  uv python install --default "$PYTHON_VERSION" 2>/dev/null || uv python install "$PYTHON_VERSION"
  local py; py="$(uv python find "$PYTHON_VERSION" --no-project)"
  ok "uv $(uv --version | awk '{print $2}'), Python $("$py" --version | awk '{print $2}')"
}

step_node() {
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

step_go() {
  local latest current=""
  latest="$(curl -fsSL 'https://go.dev/VERSION?m=text' | sed -n 1p)"
  [[ -x /usr/local/go/bin/go ]] && current="$(/usr/local/go/bin/go version | awk '{print $3}')"
  if [[ "$current" == "$latest" ]]; then ok "Go ${latest#go} (already latest)"; return; fi
  local file="${latest}.linux-${ARCH}.tar.gz" tmp sha
  tmp="$(mktemp -d)"
  sha="$(curl -fsSL 'https://go.dev/dl/?mode=json' | jq -r --arg f "$file" '.[].files[] | select(.filename == $f) | .sha256')"
  fetch_verified "https://go.dev/dl/$file" "$tmp/$file" "$sha"
  sudo rm -rf /usr/local/go
  sudo tar -C /usr/local -xzf "$tmp/$file"
  rm -rf "$tmp"
  ok "Go ${latest#go} installed in /usr/local/go"
}

step_docker() {
  if ! have docker; then
    local repo="https://download.docker.com/linux/ubuntu"
    if curl -fsI "$repo/dists/$VERSION_CODENAME/Release" >/dev/null 2>&1; then
      sudo install -m 0755 -d /etc/apt/keyrings
      sudo curl -fsSL "$repo/gpg" -o /etc/apt/keyrings/docker.asc
      sudo chmod a+r /etc/apt/keyrings/docker.asc
      echo "deb [arch=$ARCH signed-by=/etc/apt/keyrings/docker.asc] $repo $VERSION_CODENAME stable" \
        | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
      sudo apt-get update -y
      sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
      note "Docker from Docker's own repository"
    else
      note "Docker's repository has no '$VERSION_CODENAME' yet; using Ubuntu's docker.io package"
      sudo apt-get install -y docker.io docker-buildx docker-compose-v2
    fi
  fi
  if ! docker_group_listed; then
    sudo usermod -aG docker "$USER"
    note "added $USER to the docker group (takes effect in a new session)"
  fi
  if systemd_running; then
    sudo systemctl enable --now docker >/dev/null 2>&1 || true
  fi
  ok "$(docker --version)"
}

step_kubectl() {
  local latest current=""
  latest="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
  have kubectl && current="$(kubectl version --client -o json 2>/dev/null | jq -r .clientVersion.gitVersion)"
  if [[ "$current" == "$latest" ]]; then ok "kubectl $latest (already latest)"; return; fi
  local url="https://dl.k8s.io/release/$latest/bin/linux/$ARCH/kubectl" tmp
  tmp="$(mktemp -d)"
  fetch_verified "$url" "$tmp/kubectl" "$(curl -fsSL "$url.sha256")"
  sudo install -m 0755 "$tmp/kubectl" /usr/local/bin/kubectl
  rm -rf "$tmp"
  ok "kubectl $latest"
}

step_k9s() {
  local tag current=""
  tag="$(gh_latest_tag derailed/k9s)"
  have k9s && current="$(k9s version --short 2>/dev/null | awk '/Version/ {print $2}')"
  if [[ "$current" == "$tag" ]]; then ok "k9s $tag (already latest)"; return; fi
  local file="k9s_linux_${ARCH}.deb" base="https://github.com/derailed/k9s/releases/download/$tag" tmp sha
  tmp="$(mktemp -d)"
  sha="$(curl -fsSL "$base/checksums.sha256" | awk -v f="$file" '$2 == f { print $1 }')"
  fetch_verified "$base/$file" "$tmp/$file" "$sha"
  chmod 755 "$tmp"; chmod 644 "$tmp/$file"   # so apt's _apt user can read it
  sudo apt-get install -y "$tmp/$file"
  rm -rf "$tmp"
  ok "k9s $tag"
}

step_minikube() {
  local url="https://storage.googleapis.com/minikube/releases/latest/minikube-linux-$ARCH" tmp
  local latest_sha; latest_sha="$(curl -fsSL "$url.sha256")"
  if have minikube && echo "$latest_sha  $(command -v minikube)" | sha256sum --check --status; then
    ok "minikube $(minikube version --short) (already latest)"
  else
    tmp="$(mktemp -d)"
    fetch_verified "$url" "$tmp/minikube" "$latest_sha"
    sudo install -m 0755 "$tmp/minikube" /usr/local/bin/minikube
    rm -rf "$tmp"
    ok "minikube $(minikube version --short)"
  fi
  if (( INSTALL_DOCKER )); then
    minikube config set driver docker >/dev/null
    note "minikube driver set to docker (start a cluster with: minikube start)"
  else
    note "Docker is turned off in config.sh; choose a minikube driver yourself"
  fi
}

# From GitHub's apt repo; Ubuntu's gh package lags well behind.
step_gh() {
  local key=/etc/apt/keyrings/githubcli-archive-keyring.gpg
  local list=/etc/apt/sources.list.d/github-cli.list
  if [[ ! -f "$list" ]]; then
    sudo install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo tee "$key" >/dev/null
    sudo chmod go+r "$key"
    echo "deb [arch=$ARCH signed-by=$key] https://cli.github.com/packages stable main" | sudo tee "$list" >/dev/null
    sudo apt-get update -y
  fi
  sudo apt-get install -y gh
  ok "$(gh --version | head -n1)"
}

step_claude_code() {
  if have claude; then
    claude update >/dev/null 2>&1 || true
  else
    run_installer https://claude.ai/install.sh
  fi
  ok "Claude Code $(claude --version 2>/dev/null | head -n1)"
}

step_git_config() {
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

# Is there a Host entry for exactly github.com? (github.com-work doesn't count)
ssh_config_has_github() {
  [[ -f "$HOME/.ssh/config" ]] &&
    grep -Eiq '^[[:space:]]*Host[[:space:]]+([^#]*[[:space:]])?github\.com([[:space:]]|#|$)' "$HOME/.ssh/config"
}

step_ssh_key() {
  mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
  if (( MAKE_SSH_KEY )) && [[ ! -f "$SSH_KEY" ]]; then
    ssh-keygen -t ed25519 -C "$GIT_EMAIL" -f "$SSH_KEY" -N "$SSH_PASSPHRASE" -q
    ok "created $(tilde "$SSH_KEY")"
  fi
  # Host keys from GitHub's API (works when port 22 is blocked), keyscan as backup
  if ! ssh-keygen -F github.com >/dev/null 2>&1; then
    local keys
    keys="$(curl -fsSL https://api.github.com/meta 2>/dev/null | jq -r '.ssh_keys[]? | "github.com " + .' 2>/dev/null || true)"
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

step_shell_config() {
  mkdir -p "$CODE_DIR"

  # same dirs as PATH_DIRS in lib.sh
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

run_step       "WSL: systemd"              step_wsl_systemd
run_step       "Base system + tools (apt)" step_apt_base
run_step       "lazygit"                   step_lazygit_fallback
run_step       "oh-my-posh"                step_oh_my_posh
run_step_if "$INSTALL_PYTHON"      "Python (uv)"       step_python
run_step_if "$INSTALL_NODE"        "Node (fnm + pnpm)" step_node
run_step_if "$INSTALL_GO"          "Go"                step_go
run_step_if "$INSTALL_DOCKER"      "Docker Engine"     step_docker
run_step_if "$INSTALL_K8S"         "kubectl"           step_kubectl
run_step_if "$INSTALL_K8S"         "k9s"               step_k9s
run_step_if "$INSTALL_K8S"         "minikube"          step_minikube
run_step_if "$INSTALL_GH"          "GitHub CLI"        step_gh
run_step_if "$INSTALL_CLAUDE_CODE" "Claude Code"       step_claude_code
run_step       "Git config"                step_git_config
run_step       "SSH"                       step_ssh_key
run_step       "Shell config (zsh)"        step_shell_config

# The steps ran in subshells, so work this out here.
systemd_running || NEEDS_RESTART=1
if (( INSTALL_DOCKER )) && have docker && ! docker_group_active; then NEEDS_RESTART=1; fi
[[ "$(login_shell)" != "$(command -v zsh)" ]] || [[ "${SHELL:-}" == *zsh ]] || NEEDS_RESTART=1

# --- add the ssh key to github ---
# ssh -T exits 1 even when it works, so check the message instead.
github_ssh_ok() { local out; out="$(ssh -T "$@" git@github.com 2>&1 || true)"; [[ "$out" == *"successfully authenticated"* ]]; }

if [[ -f "$SSH_KEY.pub" ]] && ! github_ssh_ok -o BatchMode=yes -o ConnectTimeout=10; then
  printf '\n%sAdd your SSH key to GitHub%s\n' "$C_BOLD" "$C_OFF"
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
    if github_ssh_ok; then
      ok "GitHub accepts your SSH key"
    else
      warn "GitHub did not accept the key yet. Test later with: ssh -T git@github.com"
    fi
  fi
fi

# --- gh login ---
if (( INSTALL_GH )) && have gh && ! gh auth status >/dev/null 2>&1; then
  printf '\n%sLog in to the GitHub CLI%s\n' "$C_BOLD" "$C_OFF"
  if ask_yes "  Run 'gh auth login' now?" Y; then
    # the SSH key is handled above, so don't let gh upload another one
    BROWSER=wslview gh auth login --hostname github.com --git-protocol ssh --web --skip-ssh-key \
      || warn "gh login didn't finish. Try again later with: gh auth login"
  fi
fi

# --- summary ---
echo
if (( ${#FAILED_STEPS[@]} )); then
  warn "These steps did not finish: ${FAILED_STEPS[*]}"
  warn "Fix the cause shown above (often a network hiccup) and run the script again."
else
  ok "All steps finished."
fi
if (( NEEDS_RESTART )); then
  echo
  printf '%sOne more thing:%s close this window, run this in PowerShell, then reopen Ubuntu:\n' "$C_BOLD" "$C_OFF"
  echo "    wsl --shutdown"
  echo "  (turns on systemd/Docker, the docker group and zsh for your account)"
fi
echo
echo "Check everything with:  bash \"$PROVISION_DIR/verify.sh\""
