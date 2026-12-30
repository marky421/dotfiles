#!/bin/bash
# ----------------------------------------------------------------------
# ~/.dotfiles/scripts/init-mac-personal.sh
# Mark Spain
# ----------------------------------------------------------------------

if [[ $EUID -eq 0 ]]; then
  echo "init-mac-personal.sh: refusing to run as root. Run it as your normal user; it uses sudo where needed." >&2
  exit 1
fi

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=lib/brew-env.sh disable=SC1091
. "$script_dir/lib/brew-env.sh"
if ! dotfiles_brew_env; then
  echo "Error: Homebrew is unavailable; install Homebrew before running this script." >&2
  exit 1
fi

echo ""
echo "------------------------------------------------------------------------"
echo "                 Mark Spain's bootstrap script for macs                 "
echo "------------------------------------------------------------------------"
echo "This script is designed to install all of the applications that I would "
echo "want on a new macbook computer via homebrew casks.                      "
echo ""

trust_tap() {
  local tap="$1" trust_help
  local trust_args=("$tap")
  if ! trust_help=$(brew trust --help 2>/dev/null); then
    return 0
  fi
  if [[ $trust_help == *--tap* ]]; then
    trust_args=(--tap "$tap")
  fi
  if ! brew trust "${trust_args[@]}" >/dev/null; then
    printf 'Warning: failed to trust tap %s\n' "$tap" >&2
    return 1
  fi
}

# make sure everything is good to go with homebrew
# --------------------------------------
echo "Running 'brew doctor'..."
brew doctor
echo "Running 'brew update'..."
brew update
echo ""

# Install missing formulae and casks, reporting all failures after cleanup.
failures=()
for tap in teamookla/speedtest validatedev/tap; do
  if brew tap | /usr/bin/grep -Fxq "$tap"; then
    echo "$tap already tapped (no changes)"
  elif ! brew tap "$tap"; then
    failures+=("tap: $tap")
  fi
  if ! trust_tap "$tap"; then
    failures+=("trust: $tap")
  fi
done

formulae=(
  bash-completion@2
  bat
  btop
  chafa
  cloudflare-speed-cli
  cowsay
  curl
  exiftool
  eza
  fastfetch
  fd
  fortune
  gh
  git
  gnupg
  htop
  hyfetch
  inxi
  iperf3
  jq
  lolcat
  mas
  mpv
  ncdu
  neovim
  openjdk
  p7zip
  pianobar
  pipx
  platformio
  python
  rom-tools
  speedtest
  starship
  telnet
  tmux
  transmission-cli
  tree
  vim
  websocat
  wget
  zoxide
  zsh
)

for formula in "${formulae[@]}"; do
  if brew list --formula --versions "$formula" >/dev/null 2>&1; then
    echo "$formula already installed (no changes)"
  elif ! brew install "$formula"; then
    failures+=("formula: $formula")
  fi
done

# One-time manual step (not automated): brew uninstall --cask caffeine
# then brew install --cask domzilla-caffeine (the two casks conflict).
# mqtt-explorer's cask is disabled; keep the installed app or install it by hand.
casks=(
  android-platform-tools
  appcleaner
  arduino-ide
  bartender
  battle-net
  brave-browser
  chatgpt
  codex
  curseforge
  discord
  docker-desktop
  domzilla-caffeine
  dropbox
  font-sauce-code-pro-nerd-font
  ghostty
  google-chrome
  google-drive
  grandperspective
  grok-bot
  grok-build-app
  istat-menus
  iterm2
  lastpass
  league-of-legends
  lunar
  macfuse
  nvidia-geforce-now
  permute
  plex
  quicklook-video
  raspberry-pi-imager
  steam
  sublime-text
  tailscale-app
  the-unarchiver
  transmission
  transmit
  trezor-suite
  utm
  visual-studio-code
  vlc
  wezterm
)

for cask in "${casks[@]}"; do
  if brew list --cask --versions "$cask" >/dev/null 2>&1; then
    echo "$cask already installed (no changes)"
  elif ! brew install --cask "$cask"; then
    failures+=("cask: $cask")
  fi
done

app_store_signed_in() {
  local account
  # mas account is gone/unreliable since macOS 12; MobileMeAccounts is iCloud.
  # com.apple.commerce PrimaryAccount records the App Store's signed-in account.
  if ! account=$(/usr/bin/defaults read com.apple.commerce PrimaryAccount 2>/dev/null); then
    return 1
  fi
  printf '%s\n' "$account" | /usr/bin/awk '
    /^[[:space:]]*"?identifier"?[[:space:]]*=/ {
      sub(/^[^=]*=[[:space:]]*/, "")
      sub(/[[:space:]]*;[[:space:]]*$/, "")
      gsub(/^[[:space:]"]+|[[:space:]"]+$/, "")
      if (length($0)) found = 1
    }
    END { exit !found }
  '
}

run_with_timeout() {
  local seconds="$1" command_pid watchdog_pid sleep_pid status watchdog_status
  shift
  "$@" &
  command_pid=$!
  (
    # An interrupted wait lets this trap stop the timer immediately.
    trap 'kill "$sleep_pid" 2>/dev/null; exit 0' TERM
    sleep "$seconds" &
    sleep_pid=$!
    wait "$sleep_pid"
    # Once the deadline expires, finish escalation even if TERM ends the command.
    trap '' TERM
    kill -TERM "$command_pid" 2>/dev/null || exit 0
    sleep 2
    kill -KILL "$command_pid" 2>/dev/null
    exit 124
  ) >/dev/null 2>&1 &
  watchdog_pid=$!
  wait "$command_pid" 2>/dev/null
  status=$?
  kill -TERM "$watchdog_pid" 2>/dev/null
  wait "$watchdog_pid" 2>/dev/null
  watchdog_status=$?
  if [[ $watchdog_status -eq 124 ]]; then
    return 124
  fi
  return "$status"
}

app_store_skips=0
if [[ -z ${CI:-} ]]; then
  # scripts/init-mac-personal.sh: App Store apps via mas (Mark, Dec 9, 5:09 PM PT)
  # needs the mas formula, and the Apple ID signed in to the App Store; mas installs only apps that ID owns
  if app_store_signed_in; then
    app_store_available=1
  else
    app_store_available=0
    echo "No Apple ID signed in to the App Store; skipping App Store installs. Sign in to the App Store and re-run this script."
  fi
  if [[ $app_store_available -eq 0 ]] || brew install mas; then
    mas_install() {
      local id="$1" name="$2" status
      if [[ $app_store_available -eq 0 ]]; then
        app_store_skips=$((app_store_skips + 1))
        return 0
      fi
      if mas list | /usr/bin/grep -E "^${id}[[:space:]]" >/dev/null; then
        echo "$name already installed (no changes)"
      elif run_with_timeout 600 mas install "$id"; then
        :
      else
        status=$?
        if [[ $status -eq 124 ]]; then
          echo "skipped: $name (timed out)"
          app_store_skips=$((app_store_skips + 1))
        else
          failures+=("mas: $name ($id)")
        fi
      fi
    }

    mas_install 1352778147 "Bitwarden"
    mas_install 1451685025 "WireGuard"
    mas_install 1136220934 "Infuse"
    mas_install 6469021132 "PDFgear"
    mas_install 1289583905 "Pixelmator Pro"
    mas_install 1295203466 "Windows App (formerly Microsoft Remote Desktop)"
    mas_install 1002623276 "Quiplash"
    mas_install 1153157709 "Speedtest by Ookla"
    mas_install 1246969117 "Steam Link"
    mas_install 497714887 "WebSSH"
    mas_install 497799835 "Xcode"
    mas_install 682658836 "GarageBand"
    mas_install 408981434 "iMovie"
    mas_install 361285480 "Keynote"
    mas_install 361304891 "Numbers"
    mas_install 361309726 "Pages"
    mas_install 1496833156 "Swift Playground"
  else
    failures+=("formula: mas")
  fi
else
  echo "CI is set; skipping App Store installs (no Apple ID)."
fi

echo "Finished installing brews/casks"
if (( app_store_skips )); then
  echo "Skipped App Store installs: $app_store_skips"
fi

# cleanup
# --------------------------------------
echo "Cleaning up..."
brew update && brew cleanup
echo "Finished cleaning up"
echo ""

if (( ${#failures[@]} )); then
  printf 'Installation failures:\n' >&2
  printf '  %s\n' "${failures[@]}" >&2
  exit 1
fi

echo "All done. Enjoy your new computer!"

