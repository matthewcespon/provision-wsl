# Settings for provision.sh and verify.sh.
# For one-off changes on a single machine, put overrides in config.local.sh.
# shellcheck shell=bash disable=SC2034

# --- versions and paths ---
PYTHON_VERSION="3.14"
CODE_DIR="$HOME/code"
SSH_KEY="$HOME/.ssh/id_ed25519"
POSH_THEME_URL="https://raw.githubusercontent.com/JanDeDobbeleer/oh-my-posh/main/themes/jandedobbeleer.omp.json"

# --- what to install (1 = yes, 0 = skip) ---
INSTALL_PYTHON=1        # uv + Python
INSTALL_NODE=1          # fnm, Node LTS, pnpm
INSTALL_GO=1            # latest, in /usr/local/go
INSTALL_DOCKER=1        # Docker Engine + compose
INSTALL_K8S=1           # kubectl, k9s, minikube
INSTALL_GH=1            # GitHub CLI
INSTALL_CLAUDE_CODE=1

# --- apt packages ---
# Anything your Ubuntu release doesn't have gets skipped
APT_PACKAGES=(
  # base system
  build-essential pkg-config curl wget ca-certificates gnupg unzip zip git jq tree btop openssh-client
  # shell
  zsh zsh-autosuggestions zsh-syntax-highlighting
  # terminal tools
  ripgrep fd-find bat eza fzf zoxide tmux git-delta direnv lazygit
)
