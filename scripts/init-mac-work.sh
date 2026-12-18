#!/bin/bash
# ----------------------------------------------------------------------
# ~/.dotfiles/scripts/init-mac.sh
# Mark Spain
# ----------------------------------------------------------------------

if [[ $EUID -eq 0 ]]; then
  echo "init-mac-work.sh: refusing to run as root. Run it as your normal user; it uses sudo where needed." >&2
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

# install homebrew casks
# --------------------------------------
echo "Installing homebrew casks..."

# install fonts
brew install font-source-code-pro

# install deskflow
brew tap deskflow/tap
trust_tap deskflow/tap
brew install deskflow

# install stats
brew install stats

# add tap for clamper
brew tap validatedev/tap
trust_tap validatedev/tap

# install casks
casks=(
  appcleaner
  bitwarden
  clamper
  docker
  domzilla-caffeine
  drawio
  elgato-wave-link
  ghostty
  google-chrome
  grandperspective
  lunar
  postman
  rectangle-pro
  sublime-text
  thaw
  the-unarchiver
  transmit
  unnaturalscrollwheels
  utm
  visual-studio-code
  zoom
)

for cask in ${casks[*]}; do
  brew install --cask $cask
done

echo "Finished installing brews/casks"

# cleanup
# --------------------------------------
echo "Cleaning up..."
brew update && brew cleanup && brew cask cleanup
echo "Finished cleaning up"
echo ""

echo "All done. Enjoy your new computer!"

