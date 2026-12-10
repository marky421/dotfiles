#!/bin/bash
# ----------------------------------------------------------------------
# ~/.dotfiles/scripts/install.sh
# Mark Spain
#
# This script creates symlinks from the home directory to any desired
# dotfiles in ~/.dotfiles
# ----------------------------------------------------------------------

echo "Running install.sh"

# variables
# --------------------------------------
OS=$(uname)
dir=$HOME/.dotfiles        # dotfiles directory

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
  ln -s -- "$src" "$dst" || return 1
  links_created=$((links_created + 1))
  echo "linked:    $dst"
}

link_dotfile() {
  link_into_place "$dir/$1" "$HOME/.$1"
}

# install homebrew if on Mac
# --------------------------------------
if [[ $OS == Darwin ]]; then
  echo "Checking for homebrew..."
  if [[ ! -a /opt/homebrew/bin/brew ]]; then
    echo "Installing homebrew..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    eval "$(/opt/homebrew/bin/brew shellenv)"
    echo "Finished installing homebrew"
  else
    echo "Found homebrew"
  fi
fi

# update linux packages before installing new things
# --------------------------------------
if [[ $OS == Linux ]]; then
  sudo apt update
  sudo apt upgrade -y
fi

# install os-agnostic packages
# --------------------------------------
packages=(zsh vim htop file ncdu curl wget gpg inxi jq tmux tree bat chafa exiftool btop)
# install using homebrew or apt dpending on OS
[[ $OS == Darwin ]] && brew install "${packages[@]}"
[[ $OS == Linux  ]] && sudo apt install -y "${packages[@]}"

# install linux-specific packages
# --------------------------------------
if [[ $OS == Linux ]]; then
  linux_packages=(lsb-release apt-transport-https fontconfig ca-certificates libcap2-bin pass gpg unzip neowofetch)
  sudo apt install -y "${linux_packages[@]}"

  # install speedtest cli
  curl -s https://packagecloud.io/install/repositories/ookla/speedtest-cli/script.deb.sh | sudo bash
  sudo apt install -y speedtest

  # install eza
  sudo mkdir -p /etc/apt/keyrings
  wget -qO- https://raw.githubusercontent.com/eza-community/eza/main/deb.asc | sudo gpg --dearmor -o /etc/apt/keyrings/gierens.gpg
  echo "\
Types: deb
URIs: http://deb.gierens.de/
Suites: stable
Components: main
Signed-By: /etc/apt/keyrings/gierens.gpg
" | sudo tee /etc/apt/sources.list.d/gierens.sources
  sudo chmod 644 /etc/apt/keyrings/gierens.gpg /etc/apt/sources.list.d/gierens.sources
  sudo apt update
  sudo apt install -y eza

  # symlink bat -> batcat if on Linux
  mkdir -p "$HOME/.local/bin"
  ln -sfn /usr/bin/batcat "$HOME/.local/bin/bat"

  # install zoxide
  if ! command -v zoxide >/dev/null 2>&1; then
    curl -sSfL https://raw.githubusercontent.com/ajeetdsouza/zoxide/main/install.sh | sh
  else
    echo "zoxide already installed (no changes)"
  fi

  # source functions so the install functions are available
  # Functions are supplied by the dotfiles checkout.
  # shellcheck source=/dev/null
  source "$dir/functions.zsh" || exit 1
  
  # install fastfetch
  update_fastfetch

  # install fd
  update_fd

fi

# install Mac-specific packages
# --------------------------------------
if [[ $OS == Darwin ]]; then
  mac_packages=(bash-completion@2 cowsay eza fastfetch fd fortune gh hyfetch p7zip pianobar pipx python3 pyenv zoxide)
  brew install "${mac_packages[@]}"

  # install speedtest cli
  brew tap teamookla/speedtest
  brew update
  if ! brew list --versions speedtest >/dev/null 2>&1; then
    brew install speedtest
  else
    echo "speedtest already installed (no changes)"
  fi

  # install cloudflare speedtest cli
  brew tap validatedev/tap
  brew update
  brew install cloudflare-speed-cli

  # install java 
  if [[ $(java -version 2>&1) != *openjdk* ]]; then
    brew install java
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

# install fzf
# --------------------------------------
if [[ ! -d "$HOME/.fzf" ]]; then
  git clone --depth 1 https://github.com/junegunn/fzf.git "$HOME/.fzf" || exit 1
  "$HOME/.fzf/install" --all --key-bindings --completion --no-update-rc --no-bash --no-zsh --no-fish || exit 1
else
  echo "Keeping existing $HOME/.fzf (no changes)"
fi

# install fzf-git
# --------------------------------------
if [[ ! -d "$HOME/.fzf-git.sh" ]]; then
  git clone --depth 1 https://github.com/junegunn/fzf-git.sh "$HOME/.fzf-git.sh" || exit 1
else
  echo "Keeping existing $HOME/.fzf-git.sh (no changes)"
fi

# install nerd font (SauceCodePro -- derived from Source-Code-Pro)
# --------------------------------------
if [[ $OS == Darwin ]]; then
  brew install --cask font-sauce-code-pro-nerd-font
fi
if [[ $OS == Linux ]]; then
  font_dir="$HOME/.local/share/fonts"
  if compgen -G "$font_dir/*SauceCodePro*" >/dev/null; then
    echo "SauceCodePro font already installed (no changes)"
  else
    mkdir -p "$font_dir" || exit 1
    wget -P "$font_dir" https://github.com/ryanoasis/nerd-fonts/releases/latest/download/SourceCodePro.zip &&
      unzip -oq "$font_dir/SourceCodePro.zip" -d "$font_dir" &&
      fc-cache -fv || exit 1
  fi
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
  sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
else
  echo "Oh My Zsh already installed (no changes)"
fi
if [[ ! -d "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fast-syntax-highlighting" ]]; then
  git clone https://github.com/zdharma-continuum/fast-syntax-highlighting.git "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fast-syntax-highlighting" || exit 1
else
  echo "Keeping existing ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fast-syntax-highlighting (no changes)"
fi
if [[ ! -d "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/zsh-autosuggestions" ]]; then
  git clone https://github.com/zsh-users/zsh-autosuggestions "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/zsh-autosuggestions" || exit 1
else
  echo "Keeping existing ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/zsh-autosuggestions (no changes)"
fi
if [[ ! -d "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/ohmyzsh-full-autoupdate" ]]; then
  git clone https://github.com/Pilaton/OhMyZsh-full-autoupdate.git "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/ohmyzsh-full-autoupdate" || exit 1
else
  echo "Keeping existing ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/ohmyzsh-full-autoupdate (no changes)"
fi
if [[ ! -d "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fzf-tab" ]]; then
  git clone https://github.com/Aloxaf/fzf-tab "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fzf-tab" || exit 1
else
  echo "Keeping existing ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fzf-tab (no changes)"
fi

# install themes
# --------------------------------------
# copy custom (old) zsh theme in case we want to use it again
theme_dir="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes"
mkdir -p "$theme_dir" || exit 1
if ! cmp -s "$dir/markspain.zsh-theme" "$theme_dir/markspain.zsh-theme"; then
  cp "$dir/markspain.zsh-theme" "$theme_dir/markspain.zsh-theme" || exit 1
fi
# install powerlevel10k
if [[ ! -d "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k" ]]; then
  git clone --depth=1 https://github.com/romkatv/powerlevel10k.git "${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k" || exit 1
else
  echo "Keeping existing ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k (no changes)"
fi

# install starship
# --------------------------------------
[[ $OS == Darwin ]] && brew install starship
if [[ $OS == Linux ]]; then
  if ! command -v starship >/dev/null 2>&1; then
    curl -sS https://starship.rs/install.sh | sh -s -- -y
  else
    echo "starship already installed (no changes)"
  fi
fi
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
