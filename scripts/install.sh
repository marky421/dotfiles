#!/bin/bash
# ----------------------------------------------------------------------
# ~/.dotfiles/scripts/install.sh
# Mark Spain
#
# This script creates symlinks from the home directory to any desired
# dotfiles in ~/.dotfiles
# ----------------------------------------------------------------------

if [[ $EUID -eq 0 ]]; then
  echo "install.sh: refusing to run as root. Run it as your normal user; it uses sudo where needed." >&2
  exit 1
fi

echo "Running install.sh"
export GIT_TERMINAL_PROMPT=0

# variables
# --------------------------------------
OS=$(uname)
dir=$HOME/.dotfiles        # dotfiles directory

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=lib/brew-env.sh disable=SC1091
. "$script_dir/lib/brew-env.sh"

# make a backup directory and cd to dotfiles directory
# --------------------------------------
cd "$dir" || exit 1

# list of files/folders to symlink in homedir
# --------------------------------------
files=(aliases.zsh bin env.zsh extras.zsh functions.zsh gitconfig lessfilter p10k.zsh tmux.conf vim zlogout zshrc)

BACKUP_DIR="$HOME/.dotfiles_backup/$(date +%Y%m%d-%H%M%S)"
backup_ready=false
links_created=0
links_ok=0
backups=0

backup_existing() {
  local dst="$1" backup base suffix=0
  if [[ $backup_ready == false ]]; then
    base="$BACKUP_DIR"
    while [[ -e $BACKUP_DIR || -L $BACKUP_DIR ]]; do
      suffix=$((suffix + 1))
      BACKUP_DIR="$base-$suffix"
    done
    mkdir -p "$BACKUP_DIR" || return 1
    backup_ready=true
  fi
  # Preserve paths relative to HOME so config files with the same name do not collide.
  backup="$BACKUP_DIR/${dst#"$HOME/"}"
  mkdir -p "$(dirname "$backup")" || return 1
  mv -- "$dst" "$backup" || return 1
  backups=$((backups + 1))
  echo "backed up: $dst -> $backup"
}

link_into_place() { # link_into_place <src-path> <dst-path>
  local src="$1" dst="$2"
  if [[ -L $dst && "$(readlink "$dst")" == "$src" ]]; then
    links_ok=$((links_ok + 1))
    echo "ok:        $dst"
    return 0
  fi
  if [[ -e $dst || -L $dst ]]; then
    backup_existing "$dst" || return 1
  fi
  mkdir -p "$(dirname "$dst")" || return 1
  ln -sfn -- "$src" "$dst" || return 1
  links_created=$((links_created + 1))
  echo "linked:    $dst"
}

link_dotfile() {
  link_into_place "$dir/$1" "$HOME/.$1"
}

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

# Install only missing packages; upgrades belong to the update script.
install_packages() {
  local package
  local missing=()
  for package in "$@"; do
    if [[ $OS == Linux ]]; then
      if [[ $(dpkg-query -W -f='${Status}' "$package" 2>/dev/null) == 'install ok installed' ]]; then
        echo "$package already installed (no changes)"
        continue
      fi
    elif brew list --formula --versions "$package" >/dev/null 2>&1; then
      echo "$package already installed (no changes)"
      continue
    fi
    missing+=("$package")
  done
  if (( ${#missing[@]} )); then
    if [[ $OS == Linux ]]; then
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}"
    else
      brew install "${missing[@]}"
    fi
  fi
}

# Refuse redirects to an insecure protocol as well as insecure starting URLs.
curl_https() {
  curl --proto '=https' --proto-redir '=https' "$@"
}

# no published signatures; https and GitHub only.
clone_latest() {
  local url="$1" destination="$2" tags tag=""
  if [[ -e $destination || -L $destination ]]; then
    echo "Keeping existing $destination (no changes)"
    return 0
  fi
  case "$url" in
    https://github.com/*) ;;
    *) echo "Refusing clone outside https GitHub: $url" >&2; return 1 ;;
  esac
  # Only these projects use release tags; the other plugins follow their default branch.
  case "$url" in
    https://github.com/romkatv/powerlevel10k*|https://github.com/Aloxaf/fzf-tab*)
      tags=$(git ls-remote --tags --refs --sort=-v:refname "$url") || return 1
      tag=$(printf '%s\n' "$tags" | awk '{sub("refs/tags/", "", $2); print $2}' |
        grep -E '^v?[0-9]+\.[0-9]+(\.[0-9]+)?$' | head -1)
      ;;
  esac
  if [[ -n $tag ]]; then
    git clone --depth 1 --branch "$tag" "$url" "$destination"
  else
    git clone --depth 1 "$url" "$destination"
  fi
}

install_homebrew() (
  local tmp
  tmp=$(mktemp) || exit 1
  trap 'rm -f "$tmp"' EXIT
  # no published check; official Homebrew installer, https only.
  curl_https -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh -o "$tmp" || exit 1
  NONINTERACTIVE=1 /bin/bash "$tmp"
)

install_oh_my_zsh() (
  local tmp
  tmp=$(mktemp) || exit 1
  trap 'rm -f "$tmp"' EXIT
  # no checksum or signature published; https only.
  curl_https -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh -o "$tmp" || exit 1
  KEEP_ZSHRC=yes RUNZSH=no CHSH=no sh "$tmp" --unattended
)

install_speedtest() (
  local tmp fingerprint ID VERSION_CODENAME
  local keyring=/etc/apt/keyrings/ookla_speedtest-cli-archive-keyring.gpg
  local source_list=/etc/apt/sources.list.d/ookla_speedtest-cli.list
  local OOKLA_KEY_FPR="C525F88FCF3A7E56CE2CF59131EB3981E723ACAA"
  if command -v speedtest >/dev/null 2>&1; then
    echo "speedtest already installed (no changes)"
    exit 0
  fi
  if [[ -f $keyring && -f $source_list ]]; then
    echo "Ookla repository already configured (no changes)"
  else
    # shellcheck source=/dev/null
    . /etc/os-release
    if [[ ! $ID =~ ^[a-z0-9-]+$ || ! $VERSION_CODENAME =~ ^[a-z0-9-]+$ ]]; then
      echo "Skipping speedtest: missing or invalid OS ID/codename." >&2
      exit 1
    fi
    tmp=$(mktemp -d) || exit 1
    trap 'rm -rf "$tmp"' EXIT
    curl_https -fsSL https://packagecloud.io/ookla/speedtest-cli/gpgkey -o "$tmp/key.asc" || exit 1
    fingerprint=$(gpg --batch --show-keys --with-colons "$tmp/key.asc" |
      awk -F: '$1 == "fpr" {print $10; exit}') || exit 1
    if [[ $fingerprint != "$OOKLA_KEY_FPR" ]]; then
      echo "Skipping speedtest: Ookla key fingerprint mismatch." >&2
      exit 1
    fi
    gpg --batch --dearmor -o "$tmp/key.gpg" "$tmp/key.asc" || exit 1
    sudo install -m 0755 -d /etc/apt/keyrings || exit 1
    sudo install -m 0644 "$tmp/key.gpg" "$keyring" || exit 1
    printf 'deb [signed-by=%s] https://packagecloud.io/ookla/speedtest-cli/%s/ %s main\n' \
      "$keyring" "$ID" "$VERSION_CODENAME" | sudo tee "$source_list" >/dev/null || exit 1
    sudo DEBIAN_FRONTEND=noninteractive apt-get update || exit 1
  fi
  install_packages speedtest
)

install_nerd_font() (
  local tmp release_url tag download_url
  local version_file="$HOME/.local/state/dotfiles/nerd-font-version"
  # An empty marker means a previous install needs to be retried.
  if [[ ! -e $version_file || -s $version_file ]] && compgen -G "$font_dir/*SauceCodePro*" >/dev/null; then
    echo "SauceCodePro font already installed (no changes)"
    [[ -s $version_file ]] && exit 0
    mkdir -p "${version_file%/*}" || exit 1
    echo unknown > "$version_file" || exit 1
    exit 0
  fi
  release_url=$(curl_https -fsSLI -o /dev/null -w '%{url_effective}' \
    https://github.com/ryanoasis/nerd-fonts/releases/latest) || exit 1
  tag=${release_url##*/}
  if [[ ! $tag =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Cannot resolve the latest Nerd Fonts release tag." >&2
    exit 1
  fi
  mkdir -p "$HOME/.local/state/dotfiles" || exit 1
  # Resolve latest once so SourceCodePro.zip and SHA-256.txt are from the same release.
  tmp=$(mktemp -d) || exit 1
  trap 'rm -rf "$tmp"' EXIT
  download_url="https://github.com/ryanoasis/nerd-fonts/releases/download/$tag"
  curl_https -fsSL "$download_url/SourceCodePro.zip" -o "$tmp/SourceCodePro.zip" || exit 1
  curl_https -fsSL "$download_url/SHA-256.txt" -o "$tmp/SHA-256.txt" || exit 1
  cd "$tmp" || exit 1
  set -o pipefail
  grep -E ' [*]?SourceCodePro\.zip$' SHA-256.txt | sha256sum -c - >/dev/null || exit 1
  mkdir -p "$font_dir" || exit 1
  : > "$version_file" || exit 1
  unzip -oq SourceCodePro.zip -d "$font_dir" || exit 1
  fc-cache -f || exit 1
  printf '%s\n' "$tag" > "$version_file"
)

# install homebrew if on Mac
# --------------------------------------
if [[ $OS == Darwin ]]; then
  echo "Checking for homebrew..."
  if [[ -x /opt/homebrew/bin/brew || -x /usr/local/bin/brew ]]; then
    echo "Found homebrew"
  else
    echo "Installing homebrew..."
    install_homebrew || exit 1
    if [[ ! -x /opt/homebrew/bin/brew && ! -x /usr/local/bin/brew ]]; then
      echo "Error: cannot find homebrew after installation" >&2
      exit 1
    fi
    echo "Finished installing homebrew"
  fi
  if ! dotfiles_brew_env; then
    echo "Error: homebrew is not on PATH after shellenv" >&2
    exit 1
  fi
fi

# refresh linux package indexes before installing missing packages
# --------------------------------------
if [[ $OS == Linux ]]; then
  sudo DEBIAN_FRONTEND=noninteractive apt-get update
fi

# install os-agnostic packages
# --------------------------------------
packages=(zsh vim htop ncdu curl wget inxi jq tmux tree bat chafa exiftool btop)
# install using homebrew or apt depending on OS
install_packages "${packages[@]}" || exit 1

# install linux-specific packages
# --------------------------------------
if [[ $OS == Linux ]]; then
  linux_packages=(file lsb-release apt-transport-https fontconfig ca-certificates libcap2-bin pass gpg unzip neowofetch eza zoxide starship fastfetch fzf)
  if ! command -v fd >/dev/null && ! command -v fdfind >/dev/null &&
     [[ $(dpkg-query -W -f='${Status}' fd-musl 2>/dev/null) != 'install ok installed' ]]; then
    linux_packages+=(fd-find)
  fi
  install_packages "${linux_packages[@]}" || exit 1

  # Repository verification failures skip speedtest without stopping the dotfiles install.
  install_speedtest || echo "Speedtest installation skipped or failed; continuing." >&2

  link_into_place /usr/bin/batcat "$HOME/.local/bin/bat" || exit 1
  if [[ -x /usr/bin/fdfind ]] && ! command -v fd >/dev/null; then
    link_into_place /usr/bin/fdfind "$HOME/.local/bin/fd" || exit 1
  fi
fi

# install Mac-specific packages
# --------------------------------------
if [[ $OS == Darwin ]]; then
  mac_packages=(gnupg bash-completion@2 cowsay eza fastfetch fd fortune gh hyfetch p7zip pianobar pipx python zoxide fzf starship)
  install_packages "${mac_packages[@]}" || exit 1

  # install speedtest cli
  brew tap teamookla/speedtest
  trust_tap teamookla/speedtest
  install_packages speedtest || exit 1

  # install cloudflare speedtest cli
  brew tap validatedev/tap
  trust_tap validatedev/tap
  install_packages cloudflare-speed-cli || exit 1

  # install java 
  if [[ $(java -version 2>&1) != *openjdk* ]]; then
    install_packages java || exit 1
    if ! [[ -e /Library/Java/JavaVirtualMachines/openjdk.jdk || -L /Library/Java/JavaVirtualMachines/openjdk.jdk ]]; then
      sudo ln -sfn /opt/homebrew/opt/openjdk/libexec/openjdk.jdk /Library/Java/JavaVirtualMachines/openjdk.jdk
    fi
  fi
  
  # copy neofetch config
  mkdir -p "$HOME/.config/neofetch"
  cp -Rn "$dir/config/neofetch/." "$HOME/.config/neofetch/"

  # copy wezterm config
  link_into_place "$dir/wezterm.lua" "$HOME/.wezterm.lua" || exit 1

  # copy ghostty config
  mkdir -p "$HOME/.config/ghostty"
  link_into_place "$dir/config/ghostty/config" "$HOME/.config/ghostty/config" || exit 1
fi

# copy fastfetch config
# --------------------------------------
mkdir -p "$HOME/.config/fastfetch"
cp -Rn "$dir/config/fastfetch/." "$HOME/.config/fastfetch/"

# install fzf-git (no releases; follow the default branch)
# --------------------------------------
clone_latest https://github.com/junegunn/fzf-git.sh "$HOME/.fzf-git.sh" || exit 1

# install nerd font (SauceCodePro -- derived from Source-Code-Pro)
# --------------------------------------
if [[ $OS == Darwin ]]; then
  if brew list --cask --versions font-sauce-code-pro-nerd-font >/dev/null 2>&1; then
    echo "SauceCodePro font already installed (no changes)"
  else
    brew install --cask font-sauce-code-pro-nerd-font || exit 1
  fi
fi
if [[ $OS == Linux ]]; then
  font_dir="$HOME/.local/share/fonts"
  install_nerd_font || exit 1
fi

# install submodules (customization files)
# --------------------------------------
git submodule update --init --recursive

# set the default shell to zsh if it isn't currently set to zsh
# --------------------------------------
if [[ $OS == Linux ]]; then
  zsh_path=$(command -v zsh) || exit 1
  passwd_entry=$(getent passwd "$USER") || exit 1
  if [[ ${passwd_entry##*:} != "$zsh_path" ]]; then
    sudo usermod -s "$zsh_path" "$USER" || exit 1
  else
    echo "Login shell already zsh (no changes)"
  fi
fi

# install zsh plugins
# --------------------------------------
if [[ ! -d $HOME/.oh-my-zsh ]]; then
  install_oh_my_zsh || exit 1
else
  echo "Oh My Zsh already installed (no changes)"
fi
clone_latest https://github.com/zdharma-continuum/fast-syntax-highlighting.git "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fast-syntax-highlighting" || exit 1
clone_latest https://github.com/zsh-users/zsh-autosuggestions "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/zsh-autosuggestions" || exit 1
clone_latest https://github.com/Aloxaf/fzf-tab "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fzf-tab" || exit 1

# install themes
# --------------------------------------
# copy custom (old) zsh theme in case we want to use it again
theme_dir="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes"
mkdir -p "$theme_dir" || exit 1
if ! cmp -s "$dir/markspain.zsh-theme" "$theme_dir/markspain.zsh-theme"; then
  cp "$dir/markspain.zsh-theme" "$theme_dir/markspain.zsh-theme" || exit 1
fi
# install powerlevel10k
clone_latest https://github.com/romkatv/powerlevel10k.git "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k" || exit 1

# configure starship (installed by the package manager above)
# --------------------------------------
mkdir -p "$HOME/.config"
link_into_place "$dir/config/starship.toml" "$HOME/.config/starship.toml" || exit 1

# copy example.extras.zsh to extras.zsh
# --------------------------------------
# any host-specific config in extras.zsh will be ignored by git
[[ -e extras.zsh || -L extras.zsh ]] || cp "$dir/example.extras.zsh" "$dir/extras.zsh" || exit 1

# copy local Git settings only once; preserve existing identities
# --------------------------------------
for config in gitconfig.local gitconfig-work; do
  if [[ -L "$HOME/.$config" && ! -e "$HOME/.$config" ]]; then
    backup_existing "$HOME/.$config" || exit 1
  fi
  if [[ -e "$HOME/.$config" || -L "$HOME/.$config" ]]; then
    echo "Keeping existing $HOME/.$config (no changes)"
  else
    cp "$dir/$config.example" "$HOME/.$config" || exit 1
    echo "Created $HOME/.$config from $config.example"
  fi
done

# back up conflicts and create symlinks to dotfiles
# --------------------------------------
for file in "${files[@]}"; do
  link_dotfile "$file" || exit 1
done

echo "...done"
echo "Please log out and back in for changes to take effect."

printf "Links: %d created, %d already ok, %d backed up\n" "$links_created" "$links_ok" "$backups"
