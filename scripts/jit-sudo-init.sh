#!/bin/bash
# ----------------------------------------------------------------------
# scripts/jit-sudo-init.sh  (dotfiles)
# Sets up just-in-time (JIT) sudo for one user on a Debian or Ubuntu server:
# Authelia apt repo + key, pam_authelia 0.1.2-1, /etc/pam.d/sudo-<username>-jit,
# /etc/sudoers.d/<username>-jit (disables mail_badpass for this user).
#
# Usage (from a clone of this repo):
#   sudo bash scripts/jit-sudo-init.sh <authelia-url> <username>
#   sudo bash scripts/jit-sudo-init.sh -h | --help
#
# Inputs:
#   <authelia-url>  Argument 1, else environment variable AUTHELIA_URL.
#                   Format: https://host or https://host:port, no path
#                   (a trailing slash is removed).
#                   Used as the Authelia base URL in the pam_authelia PAM line.
#   <username>      Argument 2, else environment variable JIT_USER.
#                   Format: a Linux username, ^[a-z_][a-z0-9_-]{0,31}$, not root.
#                   Used for the PAM service name, the sudoers file name and
#                   the sudoers rules.
#   A missing input is prompted for when a terminal (/dev/tty) is available.
#
# Example:
#   sudo bash scripts/jit-sudo-init.sh https://auth.example.com alice
#
# - Must run as root (via sudo).
# - Idempotent: anything already in the wanted state is left alone, and a
#   backup is taken only of files that will change.
# - Backups: /opt/jit-sudo-backups/<YYYYmmdd-HHMMSS>/ (root 700).
# - Never touches the stock /etc/pam.d/sudo or any other sudoers file.
# - Contains no secrets and no site-specific hostnames: the Authelia OIDC
#   client "jit-sudo" is a public device-flow client, and the apt repo and
#   signing key are Authelia's public ones.
# ----------------------------------------------------------------------
set -euo pipefail

usage() {
  cat <<'EOF_USAGE'
Set up just-in-time (JIT) sudo for one user, approved through Authelia.

Usage:
  sudo bash scripts/jit-sudo-init.sh <authelia-url> <username>

Inputs:
  <authelia-url>  Argument 1, else environment variable AUTHELIA_URL.
                  Format: https://host[:port], no path (a trailing slash is removed).
                  Used as the Authelia base URL in the pam_authelia PAM line.
  <username>      Argument 2, else environment variable JIT_USER.
                  Format: a Linux username, ^[a-z_][a-z0-9_-]{0,31}$, not root.
                  Used for /etc/pam.d/sudo-<username>-jit, /etc/sudoers.d/<username>-jit
                  and the sudoers rules.

A missing input is prompted for when a terminal (/dev/tty) is available.
The sudoers file disables mail_badpass for this user so failed JIT probes
do not generate local mail.

Options:
  -h, --help      Show this help and exit.

Example:
  sudo bash scripts/jit-sudo-init.sh https://auth.example.com alice
EOF_USAGE
}

fail_usage() {  # fail_usage <message>: specific error, then usage, both on stderr; exit 1
  echo "$1" >&2
  usage >&2
  exit 1
}

trim() {  # trim <string>: drop surrounding whitespace
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  printf '%s' "$v"
}

for arg in "$@"; do
  case $arg in
    -h|--help) usage; exit 0 ;;
  esac
done

PAM_PKG_VERSION="0.1.2-1"
KEY_URL="https://www.authelia.com/keys/authelia-security.gpg"
KEY_FPR="192085915BD608A458AC58DCE461FA1531286EEA"
KEY_DST="/etc/apt/keyrings/authelia-security.gpg"
SRC_DST="/etc/apt/sources.list.d/authelia.sources"

if [[ $EUID -ne 0 ]]; then
  echo "Run as root: sudo bash scripts/jit-sudo-init.sh <authelia-url> <username>" >&2
  exit 1
fi

# ---------- inputs: $1/$2 > AUTHELIA_URL/JIT_USER > interactive prompt ----------
have_tty() { [[ -c /dev/tty ]] && : 2>/dev/null < /dev/tty; }

# Authelia base URL
AUTHELIA_URL_IN="${1:-${AUTHELIA_URL:-}}"
if [[ -z $AUTHELIA_URL_IN ]] && have_tty; then
  read -r -p "Authelia base URL (e.g. https://auth.example.com): " AUTHELIA_URL_IN < /dev/tty || AUTHELIA_URL_IN=""
fi
# trim surrounding whitespace, then trailing slashes
AUTHELIA_URL_IN=$(trim "$AUTHELIA_URL_IN")
while [[ $AUTHELIA_URL_IN == */ ]]; do AUTHELIA_URL_IN="${AUTHELIA_URL_IN%/}"; done
if [[ -z $AUTHELIA_URL_IN ]]; then
  fail_usage "No Authelia URL given. Pass it as the first argument or set AUTHELIA_URL."
fi
if [[ ! $AUTHELIA_URL_IN =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then
  fail_usage "Invalid Authelia URL: '$AUTHELIA_URL_IN' (expected https://host or https://host:port, no path)"
fi
AUTHELIA_BASE="$AUTHELIA_URL_IN"
AUTHELIA_HOST="${AUTHELIA_BASE#https://}"

# Username to grant JIT sudo
JIT_USER_IN="${2:-${JIT_USER:-}}"
if [[ -z $JIT_USER_IN ]] && have_tty; then
  read -r -p "Username to grant JIT sudo: " JIT_USER_IN < /dev/tty || JIT_USER_IN=""
fi
JIT_USER_IN=$(trim "$JIT_USER_IN")
if [[ -z $JIT_USER_IN ]]; then
  fail_usage "No username given. Pass it as the second argument or set JIT_USER."
fi
if [[ ! $JIT_USER_IN =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
  fail_usage "Invalid username: '$JIT_USER_IN' (expected a Linux username matching ^[a-z_][a-z0-9_-]{0,31}$)"
fi
if [[ $JIT_USER_IN == root ]]; then
  fail_usage "Refusing username 'root': JIT sudo is for a non-root user."
fi
JIT_USER="$JIT_USER_IN"
PAM_DST="/etc/pam.d/sudo-${JIT_USER}-jit"
SUDOERS_DST="/etc/sudoers.d/${JIT_USER}-jit"

# visudo: Debian's /usr/sbin/visudo; on Ubuntu use visudo.ws when plain visudo is a dangling link.
VISUDO=/usr/sbin/visudo
if [[ ! -x $VISUDO && -x /usr/sbin/visudo.ws ]]; then VISUDO=/usr/sbin/visudo.ws; fi

declare -a SUMMARY=()
note() { SUMMARY+=("$1"); echo "$1"; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# ---------- wanted contents (rendered from templates with the Authelia URL and the username) ----------
cat > "$WORK/pam-jit.tmpl" <<'EOF_PAM'
#%PAM-1.0
# JIT sudo for @JIT_USER@ only.
# pam_authelia device flow; then hard deny so a failure never falls through to a password prompt.
# Used only via `Defaults:@JIT_USER@ pam_service=sudo-@JIT_USER@-jit` in /etc/sudoers.d/@JIT_USER@-jit.
# No ca-cert= (@AUTHELIA_HOST@ has a publicly trusted certificate).
auth    [success=done default=ignore] pam_authelia.so url=@AUTHELIA_URL@ method-priority=device_authorization oauth2-client-id=jit-sudo oauth2-scope=openid,authelia.pam timeout=300
auth    required pam_deny.so
@include common-account
@include common-session-noninteractive
EOF_PAM
render() {  # render <template> <output>: fill in the Authelia URL/host and the username
  # The placeholders are replaced only with validated values (URL: [A-Za-z0-9.:/-],
  # username: [a-z0-9_-]), none of which are special to sed with the | delimiter.
  sed -e "s|@AUTHELIA_URL@|$AUTHELIA_BASE|g" -e "s|@AUTHELIA_HOST@|$AUTHELIA_HOST|g" \
      -e "s|@JIT_USER@|$JIT_USER|g" "$1" > "$2"
}
render "$WORK/pam-jit.tmpl" "$WORK/pam-jit"
cat > "$WORK/sudoers-jit.tmpl" <<'EOF_SUDOERS'
# JIT sudo for @JIT_USER@. Approval via Authelia (pam_authelia device flow).
# If a @JIT_USER@-readonly file with NOPASSWD rules exists, it sorts after this one and its rules win for their commands.
Defaults:@JIT_USER@ pam_service=sudo-@JIT_USER@-jit, timestamp_type=global, timestamp_timeout=120, passwd_tries=1
Defaults:@JIT_USER@ !mail_badpass
@JIT_USER@ ALL=(ALL) PASSWD: ALL
EOF_SUDOERS
render "$WORK/sudoers-jit.tmpl" "$WORK/sudoers-jit"
printf 'Types: deb\nURIs: https://apt.authelia.com\nSuites: stable\nComponents: main\nSigned-By: /etc/apt/keyrings/authelia-security.gpg\n' > "$WORK/authelia.sources"

# ---------- preflight ----------
for c in curl gpg apt-get apt-mark dpkg-query install cmp; do
  command -v "$c" >/dev/null || { echo "missing command: $c" >&2; exit 1; }
done
[[ -x $VISUDO ]] || { echo "no visudo found" >&2; exit 1; }
id "$JIT_USER" >/dev/null 2>&1 || note "WARN: user '$JIT_USER' does not exist on this host; the JIT sudoers rules will apply once it is created"
for inc in common-account common-session-noninteractive; do
  [[ -f /etc/pam.d/$inc ]] || { echo "/etc/pam.d/$inc is missing; $PAM_DST includes it" >&2; exit 1; }
done

# ---------- backup (only files that will change) ----------
S=$(date +%Y%m%d-%H%M%S)
B="/opt/jit-sudo-backups/$S"
backup_done=0
changed=0
backup() {  # backup <path>
  if [[ -e $1 ]]; then
    if [[ $backup_done == 0 ]]; then
      install -d -m 700 -o root -g root /opt/jit-sudo-backups "$B"
      backup_done=1
    fi
    cp -a "$1" "$B/$(basename "$1")"
  fi
}

# ---------- 1. Authelia apt signing key ----------
curl -fsSL --proto '=https' --proto-redir '=https' -o "$WORK/key.gpg" "$KEY_URL"
fp=$(GNUPGHOME="$WORK" gpg --show-keys --with-colons "$WORK/key.gpg" 2>/dev/null | awk -F: '/^fpr/{print $10; exit}')
if [[ $fp != "$KEY_FPR" ]]; then
  echo "Authelia apt key fingerprint mismatch: got '$fp', expected '$KEY_FPR'" >&2
  exit 1
fi
repo_changed=0
if [[ -f $KEY_DST ]] && cmp -s "$WORK/key.gpg" "$KEY_DST"; then
  note "apt key: unchanged ($KEY_DST)"
else
  backup "$KEY_DST"
  install -d -m 755 -o root -g root /etc/apt/keyrings
  install -m 644 -o root -g root "$WORK/key.gpg" "$KEY_DST"
  repo_changed=1
  note "apt key: installed $KEY_DST (fingerprint $KEY_FPR)"
  changed=1
fi

# ---------- 2. Authelia apt source ----------
if [[ -f $SRC_DST ]] && cmp -s "$WORK/authelia.sources" "$SRC_DST"; then
  note "apt source: unchanged ($SRC_DST)"
else
  backup "$SRC_DST"
  install -m 644 -o root -g root "$WORK/authelia.sources" "$SRC_DST"
  repo_changed=1
  note "apt source: installed $SRC_DST"
  changed=1
fi

# ---------- 3. pam_authelia package (pinned) ----------
installed=$(dpkg-query -W -f='${Version}' pam_authelia 2>/dev/null || true)
if [[ $installed == "$PAM_PKG_VERSION" ]]; then
  note "package: pam_authelia $installed already installed"
else
  if [[ $repo_changed == 1 ]] || ! apt-cache policy pam_authelia 2>/dev/null | grep -q apt.authelia.com; then
    DEBIAN_FRONTEND=noninteractive apt-get update -q
  fi
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q "pam_authelia=$PAM_PKG_VERSION"
  note "package: pam_authelia $(dpkg-query -W -f='${Version}' pam_authelia) installed (was '${installed:-none}')"
  changed=1
fi
if apt-mark showhold pam_authelia | grep -qx pam_authelia; then
  note "package: pam_authelia already held"
else
  apt-mark hold pam_authelia
  note "package: pam_authelia held"
  changed=1
fi

# ---------- 4. PAM service ----------
if [[ -f $PAM_DST ]] && cmp -s "$WORK/pam-jit" "$PAM_DST"; then
  note "PAM service: unchanged ($PAM_DST)"
else
  backup "$PAM_DST"
  install -m 644 -o root -g root "$WORK/pam-jit" "$PAM_DST"
  note "PAM service: installed $PAM_DST (0644)"
  changed=1
fi

# ---------- 5. sudoers (temp file + visudo -cf, then move into place) ----------
if [[ -f $SUDOERS_DST ]] && cmp -s "$WORK/sudoers-jit" "$SUDOERS_DST"; then
  note "sudoers: unchanged ($SUDOERS_DST)"
else
  "$VISUDO" -cf "$WORK/sudoers-jit"
  backup "$SUDOERS_DST"
  TMP_SUDOERS=$(mktemp "/etc/sudoers.d/.${JIT_USER}-jit.XXXXXX")   # leading dot: sudo ignores it while staged
  install -m 440 -o root -g root "$WORK/sudoers-jit" "$TMP_SUDOERS"
  "$VISUDO" -cf "$TMP_SUDOERS"
  mv -f "$TMP_SUDOERS" "$SUDOERS_DST"
  note "sudoers: installed $SUDOERS_DST (0440)"
  changed=1
fi

# ---------- 6. final check ----------
"$VISUDO" -c

echo
echo "== jit-sudo-init summary =="
for s in "${SUMMARY[@]}"; do echo " - $s"; done
if [[ $backup_done == 1 ]]; then
  echo " - backup of replaced files: $B"
elif [[ $changed == 1 ]]; then
  echo " - only new files added; nothing to back up"
else
  echo " - no files changed; no backup taken"
fi
echo " - $VISUDO -c: OK"
echo " - not touched: /etc/pam.d/sudo or any other sudoers file"
