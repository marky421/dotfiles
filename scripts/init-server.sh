#!/bin/bash

usage() {
  cat <<'EOF_USAGE'
Usage: init-server.sh [--allow-users-with-groups] <ssh-port> <allowed-user>

  <ssh-port>      Argument 1, else env SSH_PORT, else asked. Integer 1-65535.
  <allowed-user>  Argument 2, else env SSH_ALLOWED_USER, else asked.
                  One or more user or user@host patterns, separated by spaces or commas.
                  Quote lists and wildcards (* and ?). Literal users must exist and cannot be root.
                  Existing AllowUsers patterns are preserved.
  --allow-users-with-groups
                  Permit global AllowGroups (also DOTFILES_ALLOWUSERS_FORCE=1).
                  Users must satisfy both lists. Conditional access rules still abort setup.
  -h, --help      Show this help and exit.

Example: ./init-server.sh 2222 alice     (use your own values)
EOF_USAGE
}

fail_usage() {
  echo "$1" >&2
  usage >&2
  exit 2
}

allow_users_with_groups=${DOTFILES_ALLOWUSERS_FORCE:-0}
positionals=()
for arg in "$@"; do
  case $arg in
    -h|--help) usage; exit 0 ;;
    --allow-users-with-groups) allow_users_with_groups=1 ;;
    *) positionals+=("$arg") ;;
  esac
done
set -- "${positionals[@]}"
if [[ $EUID -eq 0 ]]; then
  echo "init-server.sh: refusing to run as root. Run it as your normal user; it uses sudo where needed." >&2
  exit 1
fi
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
  read -r -p "Users or user@host patterns allowed over SSH: " allowed_user || allowed_user=""
fi
if [[ -z $allowed_user ]]; then
  fail_usage "No allowed user given. Pass argument 2 or set SSH_ALLOWED_USER to avoid a lock-out."
fi

allowed_users=()
add_allowed_user() {
  local LC_ALL=C host='[a-zA-Z0-9_.*?:-]+(/[0-9]{1,3})?'
  # Keep host lists from sshd -T intact, including negated hosts and CIDRs.
  [[ $1 =~ ^[a-zA-Z_*?][a-zA-Z0-9_.*?-]*(@!?$host(,!?$host)*)?$ ]] || return 1
  if [[ " ${allowed_users[*]} " != *" $1 "* ]]; then
    allowed_users+=("$1")
  fi
}

# read consumes only one line. Reject embedded newlines before splitting.
if [[ $allowed_user == *$'\n'* ]]; then
  fail_usage "Refusing a newline in the allowed user list."
fi
IFS=' ' read -r -a requested_users <<< "${allowed_user//,/ }"
if (( ! ${#requested_users[@]} )); then
  fail_usage "Expected at least one allowed user."
fi
for pattern in "${requested_users[@]}"; do
  add_allowed_user "$pattern" || fail_usage "Refusing invalid allowed user pattern."
  user=${pattern%%@*}
  if [[ $user == root ]]; then
    fail_usage "Refusing root: PermitRootLogin is disabled, so this would cause a lock-out."
  fi
  if [[ $user != *[\*\?]* ]] && ! id -u -- "$user" >/dev/null 2>&1; then
    fail_usage "Refusing unknown allowed user '$user': the user must exist on this host to avoid a lock-out."
  fi
done

# sshd -T omits conditional access rules. Scan before making any changes.
# SSHD_CONFIG is a test hook for the fixture's main config.
check_sshd_matches() {
  sudo bash -s -- "${SSHD_CONFIG:-/etc/ssh/sshd_config}" <<'BASH'
shopt -s nullglob
directive="^[[:space:]]*['\"]?([[:alpha:]]+)['\"]?([[:space:]]*=[[:space:]]*|[[:space:]]+|$)(.*)$"
word="^(\"([^\"]*)\"|'([^']*)'|(([^[:space:]\"'\\\\]|\\\\.)+))([[:space:]]+|$)"

scan() {
  local file=$1 in_match=$2 depth=$3 contents line keyword args pattern path
  # Expand Include globs as root, without splitting paths on whitespace.
  local IFS=
  if (( depth > 16 )); then
    echo "ERROR: SSH Include loop or excessive depth at $file" >&2
    exit 1
  fi
  contents=$(cat -- "$file") || exit 1
  while read -r line; do
    [[ $line =~ $directive ]] || continue
    keyword=${BASH_REMATCH[1]}
    args=${BASH_REMATCH[3]}
    case ${keyword,,} in
      match) in_match=1 ;;
      allowusers|allowgroups|denyusers|denygroups)
        if (( in_match )); then
          echo "ERROR: refusing to rewrite the SSH drop-in: $keyword inside Match in $file" >&2
          exit 1
        fi
        ;;
      include)
        while [[ -n $args && $args != \#* ]]; do
          if [[ ! $args =~ $word ]]; then
            echo "ERROR: cannot parse Include in $file" >&2
            exit 1
          fi
          pattern=${BASH_REMATCH[2]}${BASH_REMATCH[3]}${BASH_REMATCH[4]}
          pattern=${pattern//\\ / }
          args=${args:${#BASH_REMATCH[0]}}
          [[ $pattern == /* ]] || pattern=/etc/ssh/$pattern
          for path in $pattern; do
            scan "$path" "$in_match" "$((depth + 1))"
          done
        done
        ;;
    esac
  done <<< "$contents"
}
scan "$1" 0 0
BASH
}
check_sshd_matches || exit 1

echo "Initializing new Debian server..."

# Install Tailscale from its official apt repository. Never join a tailnet here;
# signing in is a deliberate manual step after setup.
install_tailscale() (
  set -euo pipefail
  local ID VERSION_CODENAME distro codename arch key_url list_url source_line tmp key_status list_status
  local keyring=/usr/share/keyrings/tailscale-archive-keyring.gpg
  local source=/etc/apt/sources.list.d/tailscale.list

  # shellcheck source=/dev/null
  . /etc/os-release || { echo "Unable to read /etc/os-release for Tailscale." >&2; exit 1; }
  distro=${ID:-}
  codename=${VERSION_CODENAME:-}
  case $distro in
    ubuntu|debian|raspbian) ;;
    *) echo "Skipping Tailscale: unsupported distro '$distro'." >&2; exit 0 ;;
  esac
  if [[ ! $codename =~ ^[a-z0-9-]+$ ]]; then
    echo "Skipping Tailscale: missing or invalid distro codename." >&2
    exit 0
  fi

  arch=$(dpkg --print-architecture) || { echo "Unable to determine the Debian architecture." >&2; exit 1; }
  case $arch in
    amd64|arm64|armhf|i386|mips|mips64|mips64el|mips64le|mipsel|riscv64) ;;
    *) echo "Skipping Tailscale: unsupported architecture '$arch'." >&2; exit 0 ;;
  esac

  key_url="https://pkgs.tailscale.com/stable/$distro/$codename.noarmor.gpg"
  list_url="https://pkgs.tailscale.com/stable/$distro/$codename.tailscale-keyring.list"
  source_line="deb [signed-by=$keyring] https://pkgs.tailscale.com/stable/$distro $codename main"
  if [[ $(dpkg-query -W -f='${db:Status-Status}' tailscale 2>/dev/null) == installed ]] &&
     sudo test -s "$keyring" && sudo test -s "$source" &&
     sudo grep -Fxq -- "$source_line" "$source"; then
    echo "Tailscale already installed and configured (no changes)"
  else
    if ! command -v curl >/dev/null 2>&1; then
      sudo DEBIAN_FRONTEND=noninteractive apt-get update || { echo "Unable to update apt indexes for Tailscale prerequisites." >&2; exit 1; }
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl || { echo "Unable to install Tailscale download prerequisites." >&2; exit 1; }
    fi
    tmp=$(mktemp -d) || { echo "Unable to create Tailscale temporary directory." >&2; exit 1; }
    trap 'rm -rf -- "$tmp"' EXIT
    key_status=$(curl -sSL --proto '=https' --proto-redir '=https' -w '%{http_code}' -o "$tmp/keyring" "$key_url" 2>/dev/null) || key_status=000
    if [[ $key_status == 404 || $key_status == 410 ]]; then
      echo "Skipping Tailscale: no official repository for $distro/$codename." >&2
      exit 0
    elif [[ $key_status != 200 ]]; then
      echo "Tailscale key download failed (HTTP $key_status)." >&2
      exit 1
    fi
    list_status=$(curl -sSL --proto '=https' --proto-redir '=https' -w '%{http_code}' -o "$tmp/source" "$list_url" 2>/dev/null) || list_status=000
    if [[ $list_status == 404 || $list_status == 410 ]]; then
      echo "Skipping Tailscale: no official repository for $distro/$codename." >&2
      exit 0
    elif [[ $list_status != 200 ]]; then
      echo "Tailscale source-list download failed (HTTP $list_status)." >&2
      exit 1
    fi
    if [[ ! -s $tmp/keyring ]] || ! grep -Fxq -- "$source_line" "$tmp/source"; then
      echo "Tailscale repository files were missing the keyring or expected apt source line." >&2
      exit 1
    fi
    sudo install -m 0755 -d /usr/share/keyrings || { echo "Unable to create apt keyring directory." >&2; exit 1; }
    sudo install -m 0644 "$tmp/keyring" "$keyring" || { echo "Unable to install Tailscale keyring." >&2; exit 1; }
    sudo install -m 0644 "$tmp/source" "$source" || { echo "Unable to install Tailscale apt source." >&2; exit 1; }
    sudo DEBIAN_FRONTEND=noninteractive apt-get update || { echo "Unable to update apt indexes from the Tailscale repository." >&2; exit 1; }
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y tailscale || { echo "Unable to install Tailscale." >&2; exit 1; }
  fi

  if [[ ! -d /run/systemd/system ]]; then
    sudo systemctl enable tailscaled || { echo "Unable to enable tailscaled." >&2; exit 1; }
    echo "Systemd is not running; tailscaled is enabled and will start when systemd runs."
  else
    sudo systemctl enable --now tailscaled || { echo "Unable to enable and start tailscaled." >&2; exit 1; }
  fi
)

install_tailscale || exit 1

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
  sudo DEBIAN_FRONTEND=noninteractive apt-get update || exit 1
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl gnupg || exit 1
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
  sudo DEBIAN_FRONTEND=noninteractive apt-get update || exit 1
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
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
omz="$HOME/.oh-my-zsh"
legacy=plugins/docker/_docker
if [[ -e $omz/.git && -f $omz/$legacy ]] &&
   [[ $(git -C "$omz" ls-files --others -- "$legacy") == "$legacy" ]]; then
  backup="$HOME/.dotfiles_backup/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$backup" || exit 1
  mv -n -- "$omz/$legacy" "$backup/_docker" || exit 1
fi

if command -v docker >/dev/null 2>&1; then
  completion_dir="$HOME/.local/share/zsh/site-functions"
  mkdir -p "$completion_dir" || exit 1
  tmp=$(mktemp "$completion_dir/.docker.XXXXXXXX") || exit 1
  if ! docker completion zsh > "$tmp"; then
    echo "Docker completion generation failed; keeping existing completion." >&2
  elif ! cmp -s "$tmp" "$completion_dir/_docker"; then
    mv -- "$tmp" "$completion_dir/_docker" || exit 1
  fi
  rm -f -- "$tmp"
fi

# configure neofetch
# --------------------------------------
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y neowofetch
sudo mkdir -p /opt/neofetch
sudo mkdir -p /opt/neowofetch
sudo chown root:root /opt/neofetch
sudo chown root:root /opt/neowofetch
sudo chmod 755 /opt/neofetch
sudo chmod 755 /opt/neowofetch
mkdir -p "$HOME/.config/neofetch"
mkdir -p "$HOME/.config/neowofetch"
neofetch_copied=false
if [[ ! -e $HOME/.config/neofetch/config && ! -L $HOME/.config/neofetch/config ]]; then
  cp "$dir/config/neofetch/config" "$HOME/.config/neofetch/config" || exit 1
  echo "Copying neofetch config file"
  neofetch_copied=true
fi
if [[ ! -e $HOME/.config/neowofetch/config && ! -L $HOME/.config/neowofetch/config ]]; then
  cp "$dir/config/neofetch/config" "$HOME/.config/neowofetch/config" || exit 1
  if [[ $neofetch_copied == false ]]; then
    echo "Copying neofetch config file"
  fi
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
echo "Edit custom neofetch config at your earliest convenience"

# configure sshd
# --------------------------------------
configure_sshd() (
  local tmp sshd_bin sshd_conf effective keyword pattern had_previous=0 changed=0
  sshd_bin=$(command -v sshd) || sshd_bin=/usr/sbin/sshd
  tmp=$(mktemp -d) || exit 1
  trap 'rm -rf "$tmp"' EXIT
  sshd_conf="/etc/ssh/sshd_config.d/10-$(hostname)-sshd.conf"
  # AllowUsers accumulates in Include order. Fall back to sshd's config-only
  # parser so OpenSSH still resolves the main file and all its Includes.
  if ! effective=$(sudo "$sshd_bin" -T); then
    effective=$(sudo "$sshd_bin" -G) || effective=""
  fi
  if [[ -z $effective ]]; then
    echo "ERROR: cannot determine effective AllowUsers. Refusing to rewrite the SSH drop-in." >&2
    exit 1
  fi
  if grep -q '^allowgroups ' <<< "$effective"; then
    if [[ $allow_users_with_groups != 1 ]]; then
      echo "ERROR: AllowGroups is set. Adding AllowUsers requires users to match both lists." >&2
      echo "To proceed, pass --allow-users-with-groups or set DOTFILES_ALLOWUSERS_FORCE=1." >&2
      exit 1
    fi
    echo "NOTICE: overriding the AllowGroups check. Users must match both AllowUsers and AllowGroups."
  fi
  while read -r keyword pattern; do
    [[ $keyword == allowusers ]] || continue
    if ! add_allowed_user "$pattern"; then
      echo "ERROR: cannot safely preserve an existing AllowUsers pattern. Refusing to rewrite the SSH drop-in." >&2
      exit 1
    fi
  done <<< "$effective"

  cat > "$tmp/sshd.conf" <<EOT || exit 1
# $(hostname)-specific ssh configuration
Port $ssh_port
PrintMotd no
PrintLastLog no
AddressFamily inet
PermitRootLogin no
PasswordAuthentication no
AllowUsers ${allowed_users[*]}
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
      # Replacing this file would also discard unrelated Match or Include rules.
      if ! sudo awk 'tolower($1) ~ /^(match|include)(=|$)/ { exit 1 }' "$sshd_conf"; then
        echo "ERROR: cannot safely replace an unreadable SSH drop-in or one with Match or Include rules." >&2
        exit 1
      fi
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
[[ -e /etc/update-motd.d/10-help-text ]] && sudo chmod 644 /etc/update-motd.d/10-help-text    # disable the default 10-help-text
[[ -e /etc/update-motd.d/50-motd-news ]] && sudo chmod 644 /etc/update-motd.d/50-motd-news    # disable the default 50-motd-news

# configure motd scripts
# --------------------------------------
write_motd() (
  local tmp
  tmp=$(mktemp) || exit 1
  trap 'rm -f "$tmp"' EXIT
  cat > "$tmp" || exit 1
  if ! sudo cmp -s "$tmp" "$1"; then
    # The input file is readable by the current user.
    # shellcheck disable=SC2024
    sudo tee "$1" < "$tmp" > /dev/null || exit 1
  fi
  sudo chmod "$2" "$1" || exit 1
)

# 10-uname -- don't append this one, it may already be there on Debian systems
# --------------------------------------
write_motd /etc/update-motd.d/10-uname 755 <<EOT
#!/bin/sh
uname -snrvm
EOT

# 20-logo
# --------------------------------------
write_motd /etc/update-motd.d/20-logo 755 <<EOT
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
    if ! (
      set -o pipefail
      script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
      font="$script_dir/fonts/larry3d.flf"
      if [[ ! -f $font || ! -r $font ]]; then
        echo "WARNING: missing or unreadable Larry 3D font: $font" >&2
        exit 0
      fi
      # Publish only complete output so a failed run can be retried.
      tmp=$(sudo mktemp "$LOGO.XXXXXXXX") || exit 1
      trap 'sudo rm -f "$tmp"' EXIT
      # Positional argument keeps the hostname out of the container's shell code.
      # The caller reads the font locally even when the daemon is remote.
      # shellcheck disable=SC2024
      sudo docker run --rm -i alpine:latest sh -c \
        'cat > /tmp/larry3d.flf && apk add -q figlet </dev/null >/dev/null && figlet -f /tmp/larry3d.flf "$1"' \
        sh "$(hostname)" < "$font" \
        | sudo tee "$tmp" >/dev/null || exit 1
      [[ -s $tmp ]] && sudo chmod 644 "$tmp" && sudo mv -fT "$tmp" "$LOGO"
    ); then
      echo "WARNING: failed to generate the Larry 3D MOTD banner." >&2
    fi
  else
    echo "Skipping MOTD banner: Docker daemon not available"
  fi
else
  echo "MOTD banner already exists (no changes)"
fi

# 30-neofetch
# --------------------------------------
write_motd /etc/update-motd.d/30-neofetch 755 <<EOT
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
write_motd /etc/profile.d/motd.sh 644 <<EOF
#!/bin/sh
echo ""
neowofetch --config /opt/neowofetch/config
EOF
sudo chown root:root /etc/profile.d/motd.sh

zprofile_sources_profile() {
  sudo cat /etc/zsh/zprofile 2>/dev/null | awk '
    {
      sub(/(^|[[:space:]])#.*/, "")
      # Unwrap the supported emulate command and quoted paths before
      # ignoring other quoted strings, which may contain separators.
      gsub(/emulate[[:space:]]+sh[[:space:]]+-c[[:space:]]+["\047](source|[.])[[:space:]]+\/etc\/profile["\047]/, "source /etc/profile")
      gsub(/["\047]\/etc\/profile["\047]/, "/etc/profile")
      gsub(/"[^"]*"|\047[^\047]*\047/, "_")
      n = split($0, commands, /&&|[|][|]|;/)
      for (i = 1; i <= n; i++) {
        sub(/^[[:space:]]*((then|else|do|[{])[[:space:]]+)*/, "", commands[i])
        if (commands[i] ~ /^(source|[.])[[:space:]]+\/etc\/profile([[:space:]]|$)/) found = 1
      }
    }
    END { exit !found }
  '
}

if ! zprofile_sources_profile; then
  sudo mkdir -p /etc/zsh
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

if ! grep -qsE '^[[:space:]]*[^[:space:]#]' "$HOME/.ssh/authorized_keys" &&
   ! grep -qsE '^[[:space:]]*[^[:space:]#]' "$HOME/.ssh/authorized_keys2"; then
  echo ""
  echo "ATTENTION!! Do not log out without first adding an ssh public key to ~/.ssh/authorized_keys or else you will need to connect a keyboard and display in order to log in!"
  echo ""
fi

echo ""
sshd_reload_command=sshd
command -v sshd >/dev/null 2>&1 || sshd_reload_command=/usr/sbin/sshd
echo "Keep this session open. Check the config and reload sshd manually:"
echo "  sudo $sshd_reload_command -t && sudo systemctl reload ssh"
echo "Then test key-based login from a SECOND terminal:"
login_user=${requested_users[0]%%@*}
[[ $login_user != *[\*\?]* ]] || login_user='<user>'
echo "  ssh -p $ssh_port $login_user@<server-address>"
echo "Only log out after that login succeeds."
echo ""

echo ""
echo "...done!"
echo ""
