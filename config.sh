# Settings for provision.sh.
# For changes on one machine only, put overrides in config.local.sh.
# shellcheck shell=bash disable=SC2034

# What to install. Put a # in front of a line to skip it.
TOOLS=(
  ohmyposh   # prompt theme
  python     # uv + Python $PYTHON_VERSION
  node       # fnm, Node LTS, pnpm
  go         # latest, in /usr/local/go
  docker     # Docker Engine + compose, lazydocker
# k8s        # kubectl, k9s, minikube (off by default)
  gh         # GitHub CLI
  claude     # Claude Code
)

# apt packages, always installed. Anything your Ubuntu release doesn't have is
# skipped with a note.
APT=(
  build-essential pkg-config curl wget ca-certificates gnupg unzip zip git jq tree btop openssh-client
  zsh zsh-autosuggestions zsh-syntax-highlighting
  ripgrep fd-find bat eza fzf zoxide tmux git-delta direnv lazygit
  postgresql-client
)

BANNER="$(cat <<'EOF'
  ┌─┐┬─┐┌─┐┬  ┬┬┌─┐┬┌─┐┌┐┌
  ├─┘├┬┘│ │└┐┌┘│└─┐││ ││││
  ┴  ┴└─└─┘ └┘ ┴└─┘┴└─┘┘└┘
EOF
)"

# Fill these in to skip the questions. Left empty, you're asked (with your
# current git config as the default).
GIT_NAME=""
GIT_EMAIL=""

PYTHON_VERSION="3.14"
CODE_DIR="$HOME/code"
SSH_KEY="$HOME/.ssh/id_ed25519"
POSH_THEME_URL="https://raw.githubusercontent.com/JanDeDobbeleer/oh-my-posh/main/themes/jandedobbeleer.omp.json"
