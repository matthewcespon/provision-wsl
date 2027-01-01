# provision-wsl

A script I use to set up a new Ubuntu install on WSL for development. Run
`provision.sh` on a fresh install, then `provision.sh --check` to see that
everything went in. You don't need anything installed beforehand.

## Running it

### Windows side (once per machine)

If you don't have Ubuntu yet, install it from PowerShell as admin, then restart:

```powershell
wsl --install -d Ubuntu --web-download
```

Get a Nerd Font, otherwise the prompt and the `ls` icons show up as boxes:

```powershell
winget install --id DEVCOM.JetBrainsMonoNerdFont -e
```

Then in Windows Terminal go to Settings > Ubuntu > Appearance > Font face and
pick JetBrainsMono Nerd Font. Any Nerd Font works.

Optional: VS Code with the WSL extension, so `code .` inside Ubuntu opens VS
Code connected to Linux.

### Ubuntu side

Open Ubuntu, create your user, then paste this. It downloads the repo to
`~/code/provision-wsl` and starts the script:

```bash
git clone https://github.com/matthewcespon/provision-wsl.git ~/code/provision-wsl && bash ~/code/provision-wsl/provision.sh
```

It asks a few things up front:

- your sudo password (once)
- git name and email (press Enter to keep what's already set)
- whether to create an SSH key, and a passphrase for it

After that it runs on its own. It takes a while, mostly downloads. The full
output goes to `~/.cache/provision.log` (older runs are `.1` to `.4`), and if a step fails you see the end of
it. To watch everything instead, run `bash provision.sh --verbose`. At the end it
shows your public key and offers to open GitHub's "add SSH key" page, then
offers to log you in to the GitHub CLI.

If it tells you to restart, close Ubuntu and run this in PowerShell, then open
Ubuntu again:

```powershell
wsl --shutdown
```

That turns on systemd (Docker needs it), the docker group, and zsh as your
shell. Then check everything:

```bash
bash provision.sh --check   # read-only, no sudo
```

Each line is PASS, WARN or FAIL with a hint on how to fix it.

To see your containers, run `lazydocker`: logs, restart, and `E` for a shell
inside one. `q` quits.

At the end it lists what changed, like new tools and version updates.

To update later:

```bash
cd ~/code/provision-wsl && git pull && bash provision.sh
```

You can run `provision.sh` again any time. Anything already installed gets
skipped or updated, and if a step fails (usually a network blip), the other
steps still run. Running it again usually fixes the failed step, or run only
that one:

```bash
bash provision.sh --only docker          # one step
bash provision.sh --only docker,go       # a few
bash provision.sh --check --only docker  # check only that
```

The names are the ones in `TOOLS`, plus `systemd`, `apt`, `git`, `ssh` and
`shell`. It also works for tools that are turned off in `config.sh`.
`bash provision.sh --help` lists all the options.

## What it installs

**apt:** build-essential, pkg-config, curl, wget, ca-certificates, gnupg, unzip,
zip, git, jq, tree, btop, openssh-client, zsh, zsh-autosuggestions,
zsh-syntax-highlighting, ripgrep, fd, bat, eza, fzf, zoxide, tmux, git-delta,
direnv, lazygit, postgresql-client (`psql`)

**Other tools:**

| | |
|---|---|
| oh-my-posh | prompt theme |
| uv | Python 3.14 |
| fnm | Node LTS, plus pnpm |
| Go | latest, in `/usr/local/go` |
| Docker Engine | with compose and buildx, from Docker's apt repo |
| lazydocker | terminal UI for Docker, installed with it |
| kubectl, k9s, minikube | off by default, see [Kubernetes](#kubernetes) |
| GitHub CLI (gh) | from GitHub's apt repo (Ubuntu's is out of date) |
| Claude Code | |

Go, lazydocker, kubectl, k9s and minikube are checked against their published
sha256 before installing.

## What it changes

- `/etc/wsl.conf`: sets `systemd=true` under `[boot]`, leaves everything else
- `~/.zshrc` and `~/.zshenv`: adds a block between `provision.sh managed block`
  markers (history, completion, aliases, prompt, PATH). Anything you write
  outside the markers is left alone, but edits inside get overwritten on the
  next run.
- default shell changes to zsh
- you're added to the `docker` group
- global git config: your name and email, `main` as the default branch, delta
  as the pager, and a few other defaults (see `git_install`)
- `~/.ssh/config`: adds a `github.com` entry if you don't have one
- `~/.ssh/known_hosts`: adds GitHub's host keys
- creates `~/code`

It won't replace an existing SSH key or a `github.com` entry in your ssh config.

Aliases worth knowing: `ls`/`ll`/`la`/`lt` use eza, `cat` is bat, `lg` is
lazygit, `k` is kubectl, `open` opens a file or URL in Windows.

## Tips

- Keep repos in `~/code`, not under `/mnt/c`. The Windows side is a lot slower
  from WSL.
- `z <part of a name>` jumps to a folder you've been in before.
- Ctrl+R searches history with fzf, Ctrl+T finds files.
- To change the prompt, edit `~/.config/ohmyposh/theme.omp.json` or swap in any
  theme from https://ohmyposh.dev/docs/themes.

## Changing what gets installed

Everything is in `config.sh`. The main setting is the tool list, one group
per line. To skip a group, put a `#` in front of its line. Here, no Go:

```bash
TOOLS=(
  ohmyposh   # prompt theme
  python     # uv + Python
  node       # fnm, Node LTS, pnpm
# go         # latest, in /usr/local/go
  docker     # Docker Engine + compose, lazydocker
# k8s        # kubectl, k9s, minikube
  gh         # GitHub CLI
  claude     # Claude Code
)
```

`--check` skips it too, so it won't fail on things you left out. A typo stops
the script and lists the valid names. An empty list, `TOOLS=()`, installs
only the base system: apt packages, shell, git and SSH setup.

The rest of `config.sh` is the apt package list, the Python version, where
your code folder and SSH key go, the banner, and your git name and email. Fill those last
two in and the script stops asking for them.

For changes on one machine only, create `config.local.sh` next to it. It's
loaded after `config.sh`, so anything you set there wins:

```bash
# config.local.sh
TOOLS=(ohmyposh python node gh)
GIT_NAME="Your Name"
GIT_EMAIL="you@example.com"
```

## Kubernetes

Docker Compose is enough for local work, so the Kubernetes tools are off. If you
want them, remove the `#` in front of `k8s` in `config.sh` and run
`provision.sh` again. Then:

```bash
minikube start && k9s   # :q quits k9s, minikube stop when you're done
```

minikube wants about 2 CPUs and 2 GB of RAM. If WSL runs out of memory, set
limits in `C:\Users\<you>\.wslconfig`.

Turning it off doesn't uninstall anything you already have.

## Files

- `provision.sh`: does the setup, and checks it with `--check`
- `config.sh`: what to install
- `misc/`: optional extras to run afterwards, see [misc/README.md](misc/README.md)

## Upgrading from v1

`verify.sh` and `lib.sh` are gone: use `provision.sh --check`. In your
`config.local.sh`, replace the `INSTALL_*` switches with a `TOOLS` list, and
rename `APT_PACKAGES` to `APT`.
