# Dotfiles

This repository contains my custom dotfiles. The included setup script creates
symlinks from your home directory (wherever `$HOME` points) to the files
located in `~/.dotfiles`.

The setup script will back up your existing dotfiles to `~/dotfiles_old` if you
have any dotfiles of the same name as the symlinks being created.

I prefer `zsh` as my shell of choice, so the setup script will check if it's
installed and if it isn't, will install it for you on Linux (using `apt-get`)
or prompt you to install it manually on OS X. It will then clone my fork of the
`oh-my-zsh` repository from my GitHub.

If `zsh` was already installed, if it was not already configured as the default
shell, the setup script will execute `chsh -s $(which zsh)`. This changes the
default shell to zsh. You will have to either spawn a new login shell, or
simply log out and back in for the changes to take effect.

Here's a quick breakdown of what happens when you run the setup script:

1. Back up any existing dotfiles in your home directory to `~/dotfiles_old`
2. Create symlinks to the dotfiles in `~/.dotfiles` in your home directory
3. Clone my fork of the `oh-my-zsh` repository from GitHub (to use with `zsh`)
4. Check to see if `zsh` is installed and try to install it if it isn't
5. If zsh is installed, execute `chsh -s` to set it as the default shell

## Prerequisites

Use the generic bootstrap below for a fresh Debian server. Replace the placeholders
with your per-host values from a private runbook.

```bash
# 1. As root on the fresh server (console or provider shell)
apt update && apt install -y sudo git curl
adduser <user>                # only if the user does not exist yet
usermod -aG sudo <user>

# 2. From your laptop, while password login on port 22 still works
ssh-copy-id <user>@<server-address>

# 3. Log in as <user>, then clone over https and run the server script
git clone https://github.com/marky421/dotfiles.git ~/.dotfiles
~/.dotfiles/scripts/init-server.sh <ssh-port> <user>
#   or:  SSH_PORT=<ssh-port> SSH_ALLOWED_USER=<user> ~/.dotfiles/scripts/init-server.sh
#   or:  run it with no arguments and answer the prompts

# 4. Keep this session open. Check the config, reload sshd, test from a SECOND terminal
sudo sshd -t && sudo systemctl reload ssh
ssh -p <ssh-port> <user>@<server-address>

# 5. Only after step 4 works
~/.dotfiles/scripts/install.sh
# then log out and back in
```

## Installation

```
$ git clone https://github.com/marky421/dotfiles.git ~/.dotfiles && ~/.dotfiles/scripts/install.sh
```

## Updating

Run `dotfiles update` to update the dotfiles repo, Oh My Zsh, plugin/theme repos,
packages (apt or Homebrew, including casks), and the SourceCodePro Nerd Font on
Linux. Vim bundles stay at the commits pinned in the dotfiles repo. Dirty repos
are skipped with a warning; errors make the command exit nonzero.
If a failed submodule sync leaves the repo reported as dirty, fix the error and
run `git -C ~/.dotfiles submodule update --init --recursive` before retrying.

Use `dotfiles update --dry-run` to preview changes. It may fetch Git metadata,
but does not install anything or write the update timestamp. Package previews
use existing package indexes. Replaced fonts are moved to
`~/.dotfiles_backup/<timestamp>/fonts/`.

Interactive shells remind you after 14 days since the last successful update.
Set a literal number, e.g. `export DOTFILES_UPDATE_STALE_DAYS=30`, in
`~/.extras.zsh` to change that interval. The reminder reads this setting before
Powerlevel10k's instant prompt; extras still execute in their normal load order.

## JIT sudo setup (scripts/jit-sudo-init.sh)

`scripts/jit-sudo-init.sh` sets up just-in-time (JIT) sudo for one user on a
Debian or Ubuntu server. It adds Authelia's public apt repository and signing
key, installs `pam_authelia` 0.1.2-1 (pinned), and writes a PAM service
`/etc/pam.d/sudo-<username>-jit` and a sudoers drop-in
`/etc/sudoers.d/<username>-jit`, so that user's sudo is approved through the
Authelia device-code flow. It is idempotent: anything already in the wanted
state is left alone, and only files that will change are backed up.

Requirements:

- Debian or Ubuntu
- Run as root (via `sudo`)
- An Authelia instance with a public device-flow OIDC client `jit-sudo` and the `authelia.pam` scope

Inputs:

| Input | Argument | Environment variable | Format | Purpose |
|---|---|---|---|---|
| Authelia base URL | 1 | `AUTHELIA_URL` | `https://host[:port]`, no path (a trailing slash is removed) | Used as the Authelia URL in the pam_authelia PAM line |
| Username | 2 | `JIT_USER` | A Linux username, `^[a-z_][a-z0-9_-]{0,31}$`, not `root` | Used for the PAM service name, the sudoers file name and the sudoers rules |

An argument takes precedence over the matching environment variable. A missing
input is prompted for when a terminal is available; otherwise the script prints
an error and its usage and exits 1.

Example:

```
sudo bash scripts/jit-sudo-init.sh https://auth.example.com alice
```

Run `bash scripts/jit-sudo-init.sh --help` (or `-h`) to print usage.

Backups of replaced files go to `/opt/jit-sudo-backups/<YYYYmmdd-HHMMSS>/` (root, mode 700).
