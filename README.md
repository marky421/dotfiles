# Dotfiles

Mark Spain's shell and workstation setup, installed at `~/.dotfiles`: zsh with
Oh My Zsh and Powerlevel10k or Starship, tmux, Vim, Git, and terminal configs.
Bootstrap scripts cover macOS with Homebrew and Debian/Ubuntu servers.
Run the setup scripts as your normal user, not root; they use `sudo` where needed.

## Quick install

### macOS

```sh
git clone --recurse-submodules https://github.com/marky421/dotfiles.git "$HOME/.dotfiles"
bash "$HOME/.dotfiles/scripts/install.sh"
# For a work Mac, use init-mac-work.sh instead (see its limitations below).
bash "$HOME/.dotfiles/scripts/init-mac-personal.sh"
```

Log out and back in. The personal bootstrap's App Store installs require an
Apple ID signed in to the App Store that already owns the apps.

The install is fully unattended and asks no questions: Homebrew's installer uses
`NONINTERACTIVE=1`, Oh My Zsh installs unattended, Git never asks for credentials,
and `HOMEBREW_NO_ASK=1` disables Homebrew's installation confirmation. Without an
App Store sign-in, the personal bootstrap skips all 17 App Store apps with one
message: “No Apple ID signed in to the App Store; skipping App Store installs...”.
Sign in to the App Store and re-run `scripts/init-mac-personal.sh` to install them.
The personal Mac bootstrap also installs Tailscale's standalone app with the
Homebrew `tailscale-app` cask. Sign in through the app when you want to join a
tailnet.

### Debian server

Replace the quoted placeholders before running these commands. Real per-host
values belong in a private runbook.

```sh
# As root on the fresh server, through a console or provider shell:
apt update && apt install -y sudo git curl
adduser '<user>' # only if the user does not exist yet
usermod -aG sudo '<user>'

# From your laptop, while password login still works:
ssh-copy-id '<user>@<server-address>'
ssh '<user>@<server-address>'

# On the server, logged in as that user:
git clone --recurse-submodules https://github.com/marky421/dotfiles.git "$HOME/.dotfiles"
bash "$HOME/.dotfiles/scripts/install.sh"
bash "$HOME/.dotfiles/scripts/init-server.sh" '<ssh-port>' '<user>'
# Alternatively, use environment variables:
# SSH_PORT='<ssh-port>' SSH_ALLOWED_USER='<user>' bash "$HOME/.dotfiles/scripts/init-server.sh"
# Or run without arguments and answer the prompts.

# Keep this session open. Validate and reload manually:
sudo sshd -t && sudo systemctl reload ssh

# From a SECOND terminal on your laptop, test key-based login:
ssh -p '<ssh-port>' '<user>@<server-address>'
```

Then log out and back in. The server script disables root and password SSH
login. It adds the supplied users to any existing `AllowUsers` patterns.
If global `AllowGroups` is set, the script stops unless you pass
`--allow-users-with-groups` or set `DOTFILES_ALLOWUSERS_FORCE=1`. Users must
then match both lists. Neither override permits user or group access rules
inside a `Match` block.
Keep the original session open until the second login succeeds.

The server bootstrap installs Tailscale from its official apt repository and
enables `tailscaled`. To join your tailnet, replace `<host>` with the server's
hostname and run:

```sh
sudo tailscale up --hostname=<host> --accept-dns=false --advertise-tags=tag:server
```

This join command does not use `--ssh` and does not advertise or accept routes.
`--accept-dns=false` keeps the server's existing DNS configuration. Tailscale
updates arrive through normal apt upgrades.

## Migrating from the old dotfiles repo

The histories are unrelated, so start with a fresh clone. Choose another
backup name if `~/.dotfiles-old` already exists.

```sh
mv ~/.dotfiles ~/.dotfiles-old
git clone --recurse-submodules https://github.com/marky421/dotfiles.git ~/.dotfiles
```

1. Copy `extras.zsh` from the old clone or a standalone `~/.extras.zsh`
   to `~/.dotfiles/extras.zsh`.
2. Keep existing `~/.gitconfig.local` and `~/.gitconfig-work` files. If either
   is a symlink into the clone, copy its target (`gitconfig.local` or
   `gitconfig-work`) from the old clone into the new one before installing.
   If the home file is missing, copy the old version directly to that path.
3. Copy any personal `[user]` email from `~/.dotfiles-old/gitconfig` into
   `~/.gitconfig.local` (use `gitconfig.local.example` if needed) and check
   work `includeIf` paths.
4. Run `bash ~/.dotfiles/scripts/install.sh`.

## What each script installs

- **`scripts/install.sh`** installs missing shared tools such as zsh, Vim, tmux,
  jq, bat, and btop, plus apt- or Homebrew-specific tools including eza, zoxide,
  Starship, fd, fastfetch, and fzf. It sets up Oh My Zsh, syntax highlighting,
  autosuggestions, fzf-tab, Powerlevel10k, fzf-git, and the SauceCodePro Nerd Font.
  It initializes Vim submodules and links shell, Git, tmux, Vim, and prompt
  configs; macOS also gets Ghostty (primary) and WezTerm config links.
  Conflicting paths are moved to `~/.dotfiles_backup/<timestamp>/`, preserving
  their paths relative to HOME. Existing local settings are kept. A second run
  keeps installed tools and correct links and reports them as unchanged; updates
  belong to `dotfiles update`. On Linux it also sets the login shell to zsh.
- **`scripts/init-mac-personal.sh`** installs 42 casks, 43 formulae, and 17 App
  Store apps via `mas`. Categories include development (Git, Python, Neovim,
  VS Code, Docker Desktop, Xcode), terminals (Ghostty as the primary, plus iTerm2 and WezTerm), system
  utilities (iStat Menus, Lunar, SauceCodePro Nerd Font), browsers, media, games,
  and productivity apps. App Store examples include Bitwarden, WireGuard,
  Pixelmator Pro, and Apple's productivity apps. App Store installs are skipped
  with one message when no Apple ID is signed in to the App Store; sign in and
  re-run `scripts/init-mac-personal.sh` to install them. They are also skipped
  when `CI` is set. Each `mas install` has a timeout; a timed-out install counts
  as a skip, not a failure. Formulae and casks already installed are skipped.
- **`scripts/init-mac-work.sh`** installs work Mac casks such as Postman,
  Docker, VS Code, Zoom, and window/display utilities, plus supporting
  formulae. Only a syntax fix has been applied so far; a work-machine inventory
  and cleanup are pending, so its package list and legacy commands need review.
- **`scripts/init-server.sh`** installs Tailscale from its official signed apt
  repository without joining a tailnet, and Docker from its signed apt repository
  after checking the signing-key fingerprint. Arguments take precedence over
  `SSH_PORT` and `SSH_ALLOWED_USER`, then interactive prompts. It validates the
  port and accepts space- or comma-separated `user` or `user@host` patterns.
  Literal users must exist and cannot be root. It checks the new drop-in with
  `sshd -t`, restoring the previous drop-in if validation fails. Reloading is
  manual. It also configures MOTD/neowofetch and generates a figlet banner through
  a one-shot Alpine container. It keeps any nonempty `/etc/update-motd.d/logo.txt`.
  To replace an old standard-font banner with Larry 3D, delete that file and
  rerun `init-server.sh`.
- **`scripts/setup-jit-user.sh`** sets up [SSH access for a JIT user](#ssh-access-for-a-jit-user).
- **`scripts/jit-sudo-init.sh`** configures Authelia-approved sudo; see
  [JIT sudo setup](#jit-sudo-setup-scriptsjit-sudo-initsh) below.

## Local, untracked settings

The installer creates `extras.zsh` from `example.extras.zsh` once and links it as
`~/.extras.zsh`. Edit it for host-specific settings; it is ignored by Git and
never overwritten by the installer:

```sh
export PROMPT_ENGINE=p10k
export WEATHER_LOCATION='<URL-encoded-location>'
export DOTFILES_UPDATE_STALE_DAYS=14
```

Leave `WEATHER_LOCATION` unset or empty to use IP geolocation for the weather
function. Set the reminder interval to a literal number of days.

`~/.gitconfig.local` and `~/.gitconfig-work` are created once from
`gitconfig.local.example` and `gitconfig-work.example`; existing files are never
overwritten. The shared Git config includes `~/.gitconfig.local`, whose example
uses the public noreply email. Enable and adapt its commented `includeIf` paths
for work repositories, then replace `<work-email>` and configure the SSH signing
key in `~/.gitconfig-work`. Keep real identities and paths in those local files.

## Prompt

Set `PROMPT_ENGINE=p10k` (the default) or `PROMPT_ENGINE=starship` in
`~/.extras.zsh`, then start a new shell. Powerlevel10k uses `~/.p10k.zsh`;
run `p10k configure` to customize it. Starship uses `~/.config/starship.toml`.

## Updating

```sh
dotfiles update --dry-run
dotfiles update
```

The updater fast-forwards the dotfiles repo only, syncs its pinned Vim submodules,
updates Oh My Zsh, and checks Git repos under `$ZSH_CUSTOM` plugins/themes
(default `~/.oh-my-zsh/custom`). It also covers existing `~/.fzf`,
`~/.fzf-git.sh`, and tmux plugin repos. Tagged checkouts advance
to newer stable release tags; branch checkouts fast-forward their upstream.
Dirty repos are skipped with a warning; errors produce a nonzero exit status.

Homebrew formulae/casks or apt packages are upgraded. Direct release downloads
are verified against the checksum file from the same release; currently this
means the SourceCodePro Nerd Font on Linux. Replaced fonts go to
`~/.dotfiles_backup/<timestamp>/fonts/`. Other CLI tools use the package manager.

When everything is current, a second run says “nothing to do”. A non-dry run
records `~/.local/state/dotfiles/last-update` only when the update succeeds and
the timestamp file is successfully written (even if something was skipped).
Dry runs may fetch Git metadata and check release metadata, but do
not install anything or write the timestamp; package previews use cached indexes.
If submodule sync fails and leaves the repo dirty, resolve the error and run:

```sh
git -C "$HOME/.dotfiles" submodule update --init --recursive
```

Interactive shell startup prints a one-line reminder after 14 days since the
recorded update, configurable with `DOTFILES_UPDATE_STALE_DAYS`. Startup makes no
network request and asks no question; there is no reminder before the first
recorded update. Oh My Zsh's own auto-update is disabled.

## CI and contribution policy

GitHub Actions runs four jobs:

- **shellcheck:** checks Bash scripts and runs `zsh -n` on the shell config files.
  The work Mac script is checked only for ShellCheck errors pending its cleanup.
- **mac-install:** runs on `macos-latest`, runs `install.sh` first (twice for
  idempotency), then runs `init-mac-personal.sh` with App Store installs skipped.
  It repeats `install.sh` and `init-mac-personal.sh` with Homebrew removed from
  `PATH`, runs a real `update.sh`, asserts that the last-update timestamp file
  exists and is nonempty, and starts an interactive zsh.
- **server-bootstrap:** uses a `debian:latest` container to run `install.sh`
  twice, then `init-server.sh`, an update dry run, and a real `update.sh`. It
  asserts that the last-update timestamp file exists and is nonempty, then
  validates sshd.
- **gitleaks:** scans history using the default rules plus custom iStat Menus
  license/settings-file detection in `.gitleaks.toml`. The scanner download is
  verified against its release checksum file.

In both installation jobs, the scripts run through `scripts/ci-pty-run.py`, a
CI-only helper that attaches a pseudo-terminal with no input and fails the job
if a prompt appears in the output or the run times out.

`master` requires a pull request for changes, and force-pushes to `master` are
blocked. PRs are merged with merge commits because squashing this stacked series
of PRs produces a conflict in `.gitignore`. Commits must be signed (Verified).
CI runs on every pull request but is not a required check yet.
Keep contributions scoped, use placeholders for private host settings, and keep
secrets and licenses out of the repo.

## SSH access for a JIT user

After `init-server.sh`, run this from the clone on the server with the user's
public key. Replace the example address with the source address the server sees.
Keep your current session open until a new SSH login succeeds.

```sh
sudo bash scripts/setup-jit-user.sh alice --ssh-key-file ./alice.pub --from-ip 203.0.113.10
```

For an inline key without a source restriction, use this command instead.

```sh
sudo bash scripts/setup-jit-user.sh alice --ssh-key "$(cat ./alice.pub)"
```

This requires Python 3, OpenSSH and `flock`. It creates a password-disabled account
if missing and keeps an existing account's password and shell. The account
must own its home and have a group of the same name. The script installs one
public key in `.ssh/authorized_keys` under the home listed in the passwd
database. It refuses keys with supplied options and symlinks along the
destination path. It does not grant sudo access.

`--from-ip` accepts an IPv4 or IPv6 address or a network CIDR such as
`2001:db8::/32`. It sets `from="203.0.113.10"` on the key and adds
`alice@203.0.113.10` to `AllowUsers` for the first example. Supplying
`--from-ip` again updates the same key's restriction in place. Omitting it
preserves the existing key entry and all its options. The script uses the
key's existing `from=` address or CIDR for `AllowUsers`, or the bare username
for a new or unrestricted key. If the restriction cannot be reduced to a
single IP address or CIDR, setup stops. Existing `AllowUsers` tokens remain
in place, including any broader access rules.

The main SSH config must globally include `sshd_config.d/*.conf`. The
`/etc/ssh/sshd_config.d/10-$(hostname)-sshd.conf` drop-in must have exactly
one `AllowUsers` line and no `Match` or `Include` directives. If `AllowGroups`
is set, check group membership before using `--allow-users-with-groups` or
`DOTFILES_ALLOWUSERS_FORCE=1`. Both lists still apply.

The script backs up changed drop-ins under `/opt/jit-sudo-backups/`, restores
the previous drop-in if `sshd -t` fails, and reloads SSH only after a validated
change. Account and key changes survive a failed SSH validation. If reload
fails, the validated file stays on disk. Fix the service issue and retry
`sudo systemctl reload ssh` before testing the new login.

## JIT sudo setup (scripts/jit-sudo-init.sh)

`scripts/jit-sudo-init.sh` sets up just-in-time (JIT) sudo for one user on a
Debian or Ubuntu server. It adds Authelia's public apt repository and signing
key, installs the latest `pam_authelia` from that repository (unpinned, not
held), and writes a PAM service
`/etc/pam.d/sudo-<username>-jit` and a sudoers drop-in
`/etc/sudoers.d/<username>-jit`, so that user's sudo is approved through the
Authelia device-code flow. The drop-in sets `Defaults:<username> !mail_badpass`
so failed JIT probes do not generate local mail for that user. Rerun the
command to update an existing drop-in. Anything already in the wanted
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

## Layout / file map

| Path | Purpose |
|---|---|
| `scripts/` | Installers, Mac/server bootstrap, JIT sudo, and updater. |
| `scripts/lib/brew-env.sh` | Shared Homebrew PATH and no-ask setup, sourced by `install.sh`, `update.sh`, `init-mac-personal.sh`, and `init-mac-work.sh`; checks `/opt/homebrew/bin/brew` and `/usr/local/bin/brew` when brew is absent from PATH and sets `HOMEBREW_NO_ASK=1`. |
| `scripts/ci-pty-run.py` | CI-only helper that fails on interactive prompts or timeouts. |
| `zshrc`, `env.zsh`, `aliases.zsh`, `functions.zsh`, `zlogout` | Shell startup, environment, shortcuts, functions, and logout. |
| `example.extras.zsh` | Template for private host settings. |
| `p10k.zsh`, `markspain.zsh-theme` | Powerlevel10k settings and the older custom theme. |
| `gitconfig`, `gitconfig*.example` | Shared Git settings and local identity templates. |
| `tmux.conf` | tmux settings and plugin configuration. |
| `vim/`, `.gitmodules` | Vim config, Pathogen, and pinned plugin submodules. |
| `config/` | Starship, Ghostty, fastfetch, and neofetch settings. |
| `wezterm.lua` | Terminal configuration; Ghostty config lives under `config/ghostty/`. |
| `bin/`, `lessfilter` | Shell helper and file previews for less/fzf. |
| `.github/workflows/ci.yml` | CI checks and installation exercises. |
| `.gitignore`, `.gitleaks.toml` | Local-file exclusions and secret-scanning rules. |
