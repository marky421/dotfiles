#!/bin/bash

usage() {
  cat <<'EOF_USAGE'
Usage: init-server.sh <ssh-port> <allowed-user>

  <ssh-port>      Argument 1, else env SSH_PORT, else asked. Integer 1-65535.
  <allowed-user>  Argument 2, else env SSH_ALLOWED_USER, else asked.
                  Must already exist on this host (refuses otherwise, to avoid a lock-out).
  -h, --help      Show this help and exit.

Example: ./init-server.sh 2222 alice     (use your own values)
EOF_USAGE
}

fail_usage() {
  echo "$1" >&2
  usage >&2
  exit 2
}

for arg in "$@"; do
  case $arg in
    -h|--help) usage; exit 0 ;;
  esac
done
if (( $# > 2 )); then
  fail_usage "Expected at most two arguments: <ssh-port> <allowed-user>."
fi

# Validate all inputs before making any system changes.
ssh_port="${1:-${SSH_PORT:-}}"
if [[ -z $ssh_port && -t 0 ]]; then
  read -r -p "SSH port (1-65535): " ssh_port || ssh_port=""
fi
if [[ -z $ssh_port ]]; then
  fail_usage "No SSH port given. Pass argument 1 or set SSH_PORT."
fi
# Limit the length before arithmetic so even very large inputs cannot overflow.
if [[ ! $ssh_port =~ ^[1-9][0-9]{0,4}$ ]] || (( ssh_port > 65535 )); then
  fail_usage "Invalid SSH port: expected an integer 1-65535 without leading zeros."
fi

allowed_user="${2:-${SSH_ALLOWED_USER:-}}"
if [[ -z $allowed_user && -t 0 ]]; then
  read -r -p "Existing user allowed to log in over SSH: " allowed_user || allowed_user=""
fi
if [[ -z $allowed_user ]]; then
  fail_usage "No allowed user given. Pass argument 2 or set SSH_ALLOWED_USER to avoid a lock-out."
fi
if [[ ! $allowed_user =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
  fail_usage "Refusing invalid allowed user: expected ^[a-z_][a-z0-9_-]{0,31}$ to avoid a lock-out."
fi
if [[ $allowed_user == root ]]; then
  fail_usage "Refusing root: PermitRootLogin is disabled, so this would cause a lock-out."
fi
if ! id -u "$allowed_user" >/dev/null 2>&1; then
  fail_usage "Refusing unknown allowed user '$allowed_user': the user must exist on this host to avoid a lock-out."
fi

echo "Initializing new Debian server..."

dir=$HOME/.dotfiles       # dotfiles directory

# install docker
# --------------------------------------
install_docker() (
  local tmp fingerprint ID VERSION_CODENAME
  local DOCKER_KEY_FPR="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
  # shellcheck source=/dev/null
  . /etc/os-release
  case "$ID" in
    debian|ubuntu) ;;
    *) echo "Skipping Docker: unsupported OS ID: $ID" >&2; exit 1 ;;
  esac
  if [[ ! $VERSION_CODENAME =~ ^[a-z0-9-]+$ ]]; then
    echo "Skipping Docker: missing or invalid OS codename." >&2
    exit 1
  fi
  sudo apt update || exit 1
  sudo apt install -y ca-certificates curl gnupg || exit 1
  tmp=$(mktemp -d) || exit 1
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL --proto '=https' --proto-redir '=https' \
    "https://download.docker.com/linux/$ID/gpg" -o "$tmp/docker.asc" || exit 1
  fingerprint=$(gpg --batch --show-keys --with-colons "$tmp/docker.asc" |
    awk -F: '$1 == "fpr" {print $10; exit}') || exit 1
  if [[ $fingerprint != "$DOCKER_KEY_FPR" ]]; then
    echo "Skipping Docker: Docker key fingerprint mismatch." >&2
    exit 1
  fi
  sudo install -m 0755 -d /etc/apt/keyrings || exit 1
  sudo install -m 0644 "$tmp/docker.asc" /etc/apt/keyrings/docker.asc || exit 1
  sudo chmod a+r /etc/apt/keyrings/docker.asc || exit 1
  sudo tee /etc/apt/sources.list.d/docker.sources > /dev/null <<EOT || exit 1
Types: deb
URIs: https://download.docker.com/linux/$ID/
Suites: $VERSION_CODENAME
Components: stable
Signed-By: /etc/apt/keyrings/docker.asc
EOT
  sudo apt update || exit 1
  sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
)

if dpkg -s docker-ce 2>/dev/null | grep -q '^Status: install ok installed$'; then
  echo "docker-ce already installed (no changes)"
else
  install_docker || echo "Docker installation skipped or failed; continuing." >&2
fi
if command -v docker >/dev/null 2>&1; then
  if [[ " $(id -nG "$USER") " != *" docker "* ]]; then
    sudo usermod -aG docker "$USER" || exit 1
  else
    echo "User already in docker group (no changes)"
  fi
fi

# configure docker completions for zsh
# --------------------------------------
if command -v docker >/dev/null 2>&1 && [[ -d $HOME/.oh-my-zsh/plugins/docker ]]; then
  docker completion zsh > "$HOME/.oh-my-zsh/plugins/docker/_docker"
fi

# configure neofetch
# --------------------------------------
sudo apt install -y neowofetch
echo "Copying neofetch config file"
sudo mkdir -p /opt/neofetch
sudo mkdir -p /opt/neowofetch
sudo chown root:root /opt/neofetch
sudo chown root:root /opt/neowofetch
sudo chmod 755 /opt/neofetch
sudo chmod 755 /opt/neowofetch
mkdir -p "$HOME/.config/neofetch"
mkdir -p "$HOME/.config/neowofetch"
if [[ ! -e $HOME/.config/neofetch/config && ! -L $HOME/.config/neofetch/config ]]; then
  cp "$dir/config/neofetch/config" "$HOME/.config/neofetch/config" || exit 1
fi
if [[ ! -e $HOME/.config/neowofetch/config && ! -L $HOME/.config/neowofetch/config ]]; then
  cp "$dir/config/neofetch/config" "$HOME/.config/neowofetch/config" || exit 1
fi
chmod -R 755 "$HOME/.config/neofetch/"
chmod -R 755 "$HOME/.config/neowofetch/"
sudo ln -sfn "$HOME/.config/neofetch/config" /opt/neofetch/config
sudo ln -sfn "$HOME/.config/neowofetch/config" /opt/neowofetch/config
if [[ -e $HOME/.config/neowofetch/config.conf || -L $HOME/.config/neowofetch/config.conf ]]; then
  # Preserve an existing default rather than overwriting it on a later run.
  if [[ ! -e $HOME/.config/neowofetch/config.conf.default && ! -L $HOME/.config/neowofetch/config.conf.default ]]; then
    mv "$HOME/.config/neowofetch/config.conf" "$HOME/.config/neowofetch/config.conf.default" || exit 1
  else
    echo "Keeping existing neowofetch config.conf and config.conf.default (no changes)"
  fi
fi
echo "Edit custom neofetch config at your ealiest convenience"

# configure sshd
# --------------------------------------
configure_sshd() (
  local tmp sshd_bin sshd_conf had_previous=0 changed=0
  sshd_bin=$(command -v sshd) || sshd_bin=/usr/sbin/sshd
  tmp=$(mktemp -d) || exit 1
  trap 'rm -rf "$tmp"' EXIT
  sshd_conf="/etc/ssh/sshd_config.d/10-$(hostname)-sshd.conf"
  cat > "$tmp/sshd.conf" <<EOT || exit 1
# $(hostname)-specific ssh configuration
Port $ssh_port
PrintMotd no
PrintLastLog no
AddressFamily inet
PermitRootLogin no
PasswordAuthentication no
AllowUsers $allowed_user
AllowAgentForwarding no
AllowTcpForwarding yes
ChallengeResponseAuthentication no
KbdInteractiveAuthentication no
KerberosAuthentication no
GSSAPIAuthentication no
PermitEmptyPasswords no
X11Forwarding no
MaxAuthTries 3
LoginGraceTime 20
PermitUserEnvironment no
PermitTunnel no
EOT
  # Copy before overwriting, preserving ownership, permissions and any symlink.
  if sudo test -e "$sshd_conf" || sudo test -L "$sshd_conf"; then
    if sudo cmp -s "$tmp/sshd.conf" "$sshd_conf"; then
      echo "SSH drop-in already configured (no changes)"
    else
      sudo cp -a "$sshd_conf" "$tmp/previous" || exit 1
      had_previous=1
      changed=1
    fi
  else
    changed=1
  fi

  restore_sshd() {
    if (( had_previous )); then
      if ! sudo mv -fT "$tmp/previous" "$sshd_conf"; then
        # Keep the only saved copy if restoration itself fails.
        trap - EXIT
        echo "ERROR: restore failed; the previous SSH drop-in is saved at $tmp/previous. Keep this session open." >&2
        return 1
      fi
    else
      # Only remove the new file created by this invocation.
      sudo rm -f "$sshd_conf" || return 1
    fi
  }

  if (( changed )); then
    if ! sudo install -m 0644 "$tmp/sshd.conf" "$sshd_conf"; then
      restore_sshd || echo "ERROR: restoring the previous SSH drop-in failed; keep this session open." >&2
      exit 1
    fi
  fi
  if ! sudo "$sshd_bin" -t; then
    echo "ERROR: sshd configuration validation failed. Keep this session open." >&2
    if (( changed )); then
      if restore_sshd; then
        echo "SSH drop-in changes rolled back." >&2
      else
        echo "ERROR: restoring the previous SSH drop-in failed; keep this session open." >&2
      fi
    fi
    exit 1
  fi
)
configure_sshd || exit 1

# motd stuff
# --------------------------------------
# See https://web.archive.org/web/20220701000000*/https://ownyourbits.com/2017/04/05/customize-your-motd-login-message-in-debian-and-ubuntu/

# cleanup default motd
# --------------------------------------
sudo rm -f /etc/motd
sudo sed -i "s/pam_motd.so noupdate/pam_motd.so/g" /etc/pam.d/login > /dev/null
sudo sed -i "s/pam_motd.so noupdate/pam_motd.so/g" /etc/pam.d/sshd > /dev/null
[[ -e /etc/update-motd.d/10-help-text ]] && sudo chmod 644 /etc/update-motd.d/10-help-text    # disable thje default 10-help-text
[[ -e /etc/update-motd.d/50-motd-news ]] && sudo chmod 644 /etc/update-motd.d/50-motd-news    # disable the default 50-motd-news

# configure motd scripts
# --------------------------------------
sudo touch /etc/update-motd.d/10-uname
sudo touch /etc/update-motd.d/20-logo
sudo touch /etc/update-motd.d/30-neofetch
sudo chmod 755 /etc/update-motd.d/10-uname
sudo chmod 755 /etc/update-motd.d/20-logo
sudo chmod 755 /etc/update-motd.d/30-neofetch

# 10-uname -- don't append this one, it may already be there on Debian systems
# --------------------------------------
sudo tee /etc/update-motd.d/10-uname > /dev/null <<EOT
#!/bin/sh
uname -snrvm
EOT

# 20-logo
# --------------------------------------
sudo tee /etc/update-motd.d/20-logo > /dev/null <<EOT
#!/bin/sh
# -----------------------------------------------------------------------
# Go to this site, create a logo for this machine's hostname,
# and then copy it into /etc/update-mot.d/logo.txt
#   https://patorjk.com/software/taag/#p=display&f=Larry%203D&t=hostname
# -----------------------------------------------------------------------
cat /etc/update-motd.d/logo.txt
EOT
LOGO=/etc/update-motd.d/logo.txt
if [[ ! -s $LOGO ]]; then
  if sudo docker info >/dev/null 2>&1; then
    # Positional argument keeps the hostname out of the container's shell code.
    if ! (set -o pipefail
      sudo docker run --rm alpine:latest sh -c \
        'apk add -q figlet >/dev/null && { figlet -f "Larry 3D" "$1" || figlet "$1"; }' sh "$(hostname)" \
        | sudo tee "$LOGO" >/dev/null
    ); then
      echo "WARNING: failed to generate the MOTD banner." >&2
    else
      sudo chmod 644 "$LOGO"
    fi
  else
    echo "Skipping MOTD banner: Docker daemon not available"
  fi
else
  echo "MOTD banner already exists (no changes)"
fi

# 30-neofetch
# --------------------------------------
sudo tee /etc/update-motd.d/30-neofetch > /dev/null <<EOT
#!/bin/sh
# DO NOT DO THIS HERE! It will run as root instead of the logged in user.
# Instead, run this under /etc/profile.d/motd.sh
#
# ex:
#    +--------------------------------------------------------+
#    | $ sudo touch /etc/profile.d/motd.sh                    |
#    | $ sudo chown root:root /etc/profile.d/motd.sh          |
#    | $ sudo chmod 644 /etc/profile.d/motd.sh                |
#    | $ sudo bash -c 'cat > /etc/profile.d/motd.sh << EOF    |
#    |   #!/bin/sh                                            |
#    |   neowofetch --config /opt/neowofetch/config           |
#    |   EOF'                                                 |
#    +--------------------------------------------------------+
#
# If using zsh, then need to update /etc/zsh/zprofile
# as /etc/profile is only invoked for bash login shells.
# Add this to the end of /etc/zsh/zprofile
#
# ex:
#    +--------------------------------------------------------+
#    | # dotfiles: source /etc/profile                         |
#    | # ---------------------------------------------        |
#    | # Source /etc/profile, and in turn all scripts         |
#    | # in /etc/profile.d, akin to what is done for          |
#    | # bash login shells.                                   |
#    | emulate sh -c 'source /etc/profile'                    |
#    +--------------------------------------------------------+
#
# DO NOT UNCOMMENT THIS!
#neofetch --config /opt/neofetch/config
EOT
sudo touch /etc/profile.d/motd.sh
sudo chown root:root /etc/profile.d/motd.sh
sudo chmod 644 /etc/profile.d/motd.sh
sudo bash -c 'cat > /etc/profile.d/motd.sh << EOF
#!/bin/sh
echo ""
neowofetch --config /opt/neowofetch/config
EOF'
if ! grep -qF '# dotfiles: source /etc/profile' /etc/zsh/zprofile; then
  sudo tee -a /etc/zsh/zprofile > /dev/null <<EOT
# dotfiles: source /etc/profile
# ---------------------------------------------
# Source /etc/profile, and in turn all scripts
# in /etc/profile.d, akin to what is done for
# bash login shells.
emulate sh -c 'source /etc/profile'
EOT
else
  echo "zprofile already sources /etc/profile (no changes)"
fi

echo ""
echo "ATTENTION!! Do not log out without first adding an ssh public key to ~/.ssh/authorized_keys or else you will need to connect a keyboard and display in order to log in!"
echo ""

echo ""
sshd_reload_command=sshd
command -v sshd >/dev/null 2>&1 || sshd_reload_command=/usr/sbin/sshd
echo "Keep this session open. Check the config and reload sshd manually:"
echo "  sudo $sshd_reload_command -t && sudo systemctl reload ssh"
echo "Then test key-based login from a SECOND terminal:"
echo "  ssh -p $ssh_port $allowed_user@<server-address>"
echo "Only log out after that login succeeds."
echo ""

echo ""
echo "...done!"
echo ""
