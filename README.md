# provision-wsl

Scripts I use to set up a new Ubuntu install on WSL for development. Run
`provision.sh` on a fresh install, then `verify.sh` to check that everything
went in. You don't need anything installed beforehand.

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

Open Ubuntu, create your user, then go to this folder and run:

```bash
bash provision.sh
```

It asks a few things up front:

- your sudo password (once)
- git name and email (press Enter to keep what's already set)
- whether to create an SSH key, and a passphrase for it

After that it runs on its own. It takes a while, mostly downloads. At the end it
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
bash verify.sh          # quick, read-only, no sudo
bash verify.sh --full   # also runs docker hello-world
```

To try a local Kubernetes cluster:

```bash
minikube start && k9s   # :q quits k9s, minikube stop when you're done
```

You can run `provision.sh` again any time. Anything already installed gets
skipped or updated, and if a step fails (usually a network blip), the other
steps still run. Running it again usually fixes the failed step.

## What it installs

**apt:** build-essential, pkg-config, curl, wget, ca-certificates, gnupg, unzip,
zip, git, jq, tree, btop, openssh-client, zsh, zsh-autosuggestions,
zsh-syntax-highlighting, ripgrep, fd, bat, eza, fzf, zoxide, tmux, git-delta,
direnv, lazygit

**Other tools:**

| | |
|---|---|
| oh-my-posh | prompt theme |
| uv | Python 3.14 |
| fnm | Node LTS, plus pnpm |
| Go | latest, in `/usr/local/go` |
| Docker Engine | with compose and buildx, from Docker's apt repo |
| kubectl, k9s, minikube | minikube uses the docker driver |
| GitHub CLI (gh) | from GitHub's apt repo (Ubuntu's is out of date) |
| Claude Code | |

Go, kubectl, k9s, minikube and the lazygit fallback are checked against their
published sha256 before installing.

## What it changes

- `/etc/wsl.conf`: sets `systemd=true` under `[boot]`, leaves everything else
- `~/.zshrc` and `~/.zshenv`: adds a block between `provision.sh managed block`
  markers (history, completion, aliases, prompt, PATH). Anything you write
  outside the markers is left alone, but edits inside get overwritten on the
  next run.
- default shell changes to zsh
- you're added to the `docker` group
- global git config: your name and email, `main` as the default branch, delta
  as the pager, and a few other defaults (see `step_git_config`)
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
- minikube wants about 2 CPUs and 2 GB of RAM. If WSL runs out of memory, set
  limits in `C:\Users\<you>\.wslconfig`.

## Changing what gets installed

Everything lives in `config.sh`: the Python version, where your code folder
and SSH key go, the apt package list, and switches for the bigger pieces:

```bash
INSTALL_PYTHON=1
INSTALL_NODE=1
INSTALL_GO=1
INSTALL_DOCKER=1
INSTALL_K8S=1
INSTALL_GH=1
INSTALL_CLAUDE_CODE=1
```

Set one to `0` to skip it. `verify.sh` reads the same file, so it won't fail
on things you turned off.

For changes on one machine only, create `config.local.sh` next to it. It's
loaded after `config.sh`, so anything you set there wins:

```bash
# config.local.sh
INSTALL_K8S=0
PYTHON_VERSION="3.13"
```

## Files

- `provision.sh`: does the setup
- `verify.sh`: checks the setup
- `config.sh`: settings both of them read
- `lib.sh`: shared helpers (PATH, colors, a few checks)
