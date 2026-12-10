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
files="aliases.zsh bin env.zsh extras.zsh functions.zsh gitconfig lessfilter p10k.zsh tmux.conf vim zlogout zshrc"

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
packages="zsh vim htop file ncdu curl wget gpg inxi jq tmux tree bat chafa exiftool btop"
# install using homebrew or apt dpending on OS
[[ $OS == Darwin ]] && brew install $packages
[[ $OS == Linux  ]] && sudo apt install -y $packages

# install linux-specific packages
# --------------------------------------
if [[ $OS == Linux ]]; then
  linux_packages="lsb-release apt-transport-https fontconfig ca-certificates libcap2-bin pass gpg unzip neowofetch"
  sudo apt install -y $linux_packages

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
  mkdir -p $HOME/.local/bin
  ln -s /usr/bin/batcat $HOME/.local/bin/bat

  # install zoxide
  curl -sSfL https://raw.githubusercontent.com/ajeetdsouza/zoxide/main/install.sh | sh

  # source functions so the install functions are available
  source $dir/functions.zsh
  
  # install fastfetch
  update_fastfetch

  # install fd
  update_fd

fi

# install Mac-specific packages
# --------------------------------------
if [[ $OS == Darwin ]]; then
  mac_packages="bash-completion@2 cowsay eza fastfetch fd fortune gh hyfetch p7zip pianobar pipx python3 pyenv zoxide"
  brew install $mac_packages

  # install speedtest cli
  brew tap teamookla/speedtest
  brew update
  brew install speedtest --force

  # install cloudflare speedtest cli
  brew tap validatedev/tap
  brew update
  brew install cloudflare-speed-cli

  # install java 
  if [[ $(java -version 2>&1) != *openjdk* ]]; then
    brew install java
    if ! [[ -f /Library/Java/JavaVirtualMachines/openjdk.jdk ]]; then
      sudo ln -sfn /opt/homebrew/opt/openjdk/libexec/openjdk.jdk /Library/Java/JavaVirtualMachines/openjdk.jdk
    fi
  fi
  
  # copy neofetch config
  sudo rm -rf $HOME/.config/neofetch
  mkdir -p $HOME/.config/neofetch
  cp -r $dir/config/neofetch/* $HOME/.config/neofetch

  # copy wezterm config
  ln -s $dir/wezterm.lua $HOME/.wezterm.lua

  # copy ghostty config
  mkdir -p $HOME/.config/ghostty
  ln -s $dir/config/ghostty/config $HOME/.config/ghostty/config
fi

# copy fastfetch config
# --------------------------------------
mkdir -p $HOME/.config/fastfetch
cp -r $dir/config/fastfetch/* $HOME/.config/fastfetch

# install fzf
# --------------------------------------
git clone --depth 1 https://github.com/junegunn/fzf.git $HOME/.fzf
$HOME/.fzf/install --all --key-bindings --completion --no-update-rc --no-bash --no-zsh --no-fish

# install fzf-git
# --------------------------------------
git clone --depth 1 https://github.com/junegunn/fzf-git.sh $HOME/.fzf-git.sh

# install nerd font (SauceCodePro -- derived from Source-Code-Pro)
# --------------------------------------
if [[ $OS == Darwin ]]; then
  brew install --cask font-sauce-code-pro-nerd-font
fi
if [[ $OS == Linux ]]; then
  wget -P ~/.local/share/fonts https://github.com/ryanoasis/nerd-fonts/releases/latest/download/SourceCodePro.zip
  cd ~/.local/share/fonts || exit 1
  unzip SourceCodePro.zip
  rm SourceCodePro.zip
  fc-cache -fv
  cd "$dir" || exit 1
fi

# install submodules (customization files)
# --------------------------------------
git submodule update --init --recursive

# set the default shell to zsh if it isn't currently set to zsh
# --------------------------------------
[[ ! $(echo $SHELL) == $(which zsh) ]] && sudo usermod -s "$(which zsh)" $USER

# install zsh plugins
# --------------------------------------
sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
git clone https://github.com/zdharma-continuum/fast-syntax-highlighting.git ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fast-syntax-highlighting
git clone https://github.com/zsh-users/zsh-autosuggestions                  ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/zsh-autosuggestions
git clone https://github.com/Pilaton/OhMyZsh-full-autoupdate.git            ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/ohmyzsh-full-autoupdate
git clone https://github.com/Aloxaf/fzf-tab                                 ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/plugins/fzf-tab

# install themes
# --------------------------------------
# copy custom (old) zsh theme in case we want to use it again
cp $dir/markspain.zsh-theme ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/markspain.zsh-theme
# install powerlevel10k
git clone --depth=1 https://github.com/romkatv/powerlevel10k.git ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k

# install starship
# --------------------------------------
[[ $OS == Darwin ]] && brew install starship
[[ $OS == Linux  ]] && curl -sS https://starship.rs/install.sh | sh -s -- -y
mkdir -p $HOME/.config
ln -s $dir/config/starship.toml $HOME/.config/starship.toml

# copy example.extras.zsh to extras.zsh
# --------------------------------------
# any host-specific config in extras.zsh will be ignored by git
cp $dir/example.extras.zsh $dir/extras.zsh

# copy local Git settings only once; preserve existing identities
# --------------------------------------
for config in gitconfig.local gitconfig-work; do
  if [[ -e "$HOME/.$config" || -L "$HOME/.$config" ]]; then
    echo "Keeping existing $HOME/.$config (no changes)"
  else
    cp "$dir/$config.example" "$HOME/.$config" && echo "Created $HOME/.$config from $config.example"
  fi
done

# delete old dotfiles and create symlinks to new ones
# --------------------------------------
echo "Deleting any existing dotfiles from $HOME"
for file in $files; do
  if [[ -h $HOME/.$file ]]; then
    sudo rm -f $HOME/.$file
  elif [[ -f $HOME/.$file ]]; then
    sudo rm -f $HOME/.$file
  fi
  echo "Creating symlink to $file in home directory"
  ln -s $dir/$file $HOME/.$file
done

echo "...done"
echo "Please log out and back in for changes to take effect."

