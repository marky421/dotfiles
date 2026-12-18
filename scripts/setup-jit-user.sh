#!/bin/bash
# Set up key-based access independently of Authelia and sudoers.
set -euo pipefail
umask 077
export LC_ALL=C

usage() {
  cat <<'EOF'
Usage:
  sudo bash scripts/setup-jit-user.sh <username> (--ssh-key <pubkey> | --ssh-key-file <path>) [--from-ip <ip-or-cidr>] [--allow-users-with-groups]

Create a password-disabled user if missing. Existing accounts keep their
password and shell. Install one public key and append an AllowUsers token
to the init-server.sh drop-in. Requires Python 3, OpenSSH and flock.
The user must own their home and have a group of the same name.

  --ssh-key                 One quoted public key without options.
  --ssh-key-file            File containing one public key without options.
  --from-ip                 IPv4, IPv6 or network CIDR for the key and AllowUsers.
                            Omit to preserve an existing key and all its options.
                            AllowUsers uses user@address for an existing from=
                            restriction, or the bare user for new or unrestricted
                            keys. Existing AllowUsers tokens are always retained.
  --allow-users-with-groups Permit global AllowGroups (also DOTFILES_ALLOWUSERS_FORCE=1).
                            The user must still match both lists.
  -h, --help                Show this help and exit.

Examples:
  sudo bash scripts/setup-jit-user.sh alice --ssh-key-file ./alice.pub --from-ip 203.0.113.10
  sudo bash scripts/setup-jit-user.sh alice --ssh-key "$(cat ./alice.pub)"

Keep this session open until you have tested a new SSH login.
EOF
}

fail() { echo "ERROR: $*" >&2; exit 1; }
force=${DOTFILES_ALLOWUSERS_FORCE:-0}
user=${1-}
case $user in
  -h|--help) usage; exit 0 ;;
esac
(( EUID == 0 )) || fail "Run as root using sudo bash scripts/setup-jit-user.sh"
[[ $user =~ ^[a-z_][a-z0-9_-]{0,31}$ && $user != root ]] || fail "Invalid username (must be a non-root Linux username)."
shift
key_mode=
source_ip=
while (( $# )); do
  case $1 in
    -h|--help) usage; exit 0 ;;
    --allow-users-with-groups) force=1 ;;
    --ssh-key|--ssh-key-file)
      [[ -z $key_mode && $# -ge 2 ]] || fail "Supply exactly one public key."
      key_mode=$1
      key_input=$2
      shift ;;
    --from-ip)
      [[ -z $source_ip && -n ${2-} ]] || fail "Expected one non-empty --from-ip value."
      source_ip=$2
      shift ;;
    *) fail "Unknown argument. See --help." ;;
  esac
  shift
done
[[ -n $key_mode ]] || fail "Supply --ssh-key or --ssh-key-file."
command -v python3 >/dev/null || fail "Python 3 is required."
sshd_bin=$(command -v sshd) || sshd_bin=/usr/sbin/sshd
ssh_dir=/etc/ssh
backup_root=/opt/jit-sudo-backups
host=$(hostname)
dropin="$ssh_dir/sshd_config.d/10-$host-sshd.conf"

# Read files as bytes so Bash cannot silently discard NULs or extra newlines.
key=$(python3 -I - "$key_mode" "$key_input" "$source_ip" <<'PY'
import ipaddress
import os
import re
import sys
from pathlib import Path

mode, value, source = sys.argv[1:]
if source:
    try:
        if not re.fullmatch(r'[0-9a-fA-F:.]+(?:/[0-9]{1,3})?', source):
            raise ValueError
        ipaddress.ip_network(source)
    except ValueError:
        sys.exit("Invalid --from-ip address or network CIDR.")

if mode == "--ssh-key-file":
    try:
        key = Path(value).read_bytes()
    except OSError as exc:
        sys.exit(f"Cannot read public key file: {exc}")
    if key.endswith(b'\n'):
        key = key[:-1]
else:
    key = os.fsencode(value)

types = (rb'ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(?:256|384|521)|'
         rb'sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com')
pattern = rb'(?:' + types + rb') +[A-Za-z0-9+/]+={0,2}(?: .*)?'
if not os.fsdecode(key).isprintable() or not re.fullmatch(pattern, key):
    sys.exit("Expected one SSH public key without options or control characters.")
sys.stdout.buffer.write(key)
PY
)
read -r key_type blob _ <<< "$key"
printf '%s %s\n' "$key_type" "$blob" | ssh-keygen -l -f - >/dev/null || fail "Invalid SSH public key."

# Check the main Include and render only the one global AllowUsers directive
# before creating an account, installing a key or taking a backup.
[[ -f $dropin && ! -L $dropin ]] || fail "Missing or unsafe SSH drop-in: $dropin"
[[ -f $ssh_dir/sshd_config ]] || fail "Missing sshd_config with the required Include."
# Lock the directory because the drop-in itself is replaced by rename.
exec 9< "$ssh_dir/sshd_config.d"
flock -n 9 || fail "Cannot lock SSH drop-ins. Check for another setup in progress."
work=$(mktemp -d)
staged=
trap 'rm -rf "$work"; if [[ -n $staged ]]; then rm -f "$staged"; fi' EXIT
prepare_dropin() {
  python3 -I - "$ssh_dir" "$dropin" "$1" > "$work/wanted" <<'PY'
import re
import shlex
import sys
from pathlib import Path

directory, dropin, token = sys.argv[1:]
main = Path(directory) / 'sshd_config'
glob = 'sshd_config.d/*.conf'

def directive(line):
    match = re.match(r"""\s*["']?([a-zA-Z]+)["']?(?:\s*=\s*|\s+|$)""", line)
    if not match:
        return '', [], 0
    name = match[1].lower()
    if name not in ('include', 'allowusers'):
        return name, [], 0
    # A comment starts at a word boundary. A quoted or embedded # is data.
    args = []
    rest = line[match.end():]
    words = shlex.shlex(rest, posix=True)
    words.whitespace_split = True
    words.commenters = ''
    end = 0
    try:
        while rest[end:].lstrip()[:1] not in ('', '#'):
            args.append(words.get_token())
            end = words.instream.tell()
    except ValueError as exc:
        sys.exit(f"Cannot parse SSH directive: {exc}")
    return name, args, match.end() + len(rest[:end].rstrip())

def includes_dropins():
    for line in main.read_bytes().decode(errors='surrogateescape').split('\n'):
        name, args, _ = directive(line)
        if name == 'match':
            break
        if name == 'include' and (glob in args or f'{directory}/{glob}' in args):
            return True
    return False

if not includes_dropins():
    sys.exit(f"{main} must Include {glob} globally.")

lines = Path(dropin).read_bytes().decode(errors='surrogateescape').split('\n')
count = 0
for i, line in enumerate(lines):
    name, args, end = directive(line)
    if name in ('match', 'include'):
        sys.exit(f"Refusing Match or Include in {dropin}.")
    if name == 'allowusers':
        count += 1
        if token not in args:
            lines[i] = line[:end] + ' ' + token + line[end:]
if count != 1:
    sys.exit(f"Expected exactly one AllowUsers line in {dropin}.")
sys.stdout.buffer.write('\n'.join(lines).encode(errors='surrogateescape'))
PY
  changed=0
  if cmp -s "$work/wanted" "$dropin"; then
    "$sshd_bin" -t || fail "sshd -t failed. No changes made."
  else
    [[ $? == 1 ]] || fail "Cannot compare the SSH drop-in."
    changed=1
  fi
}
prepare_dropin "$user${source_ip:+@$source_ip}"

effective=$("$sshd_bin" -T) || fail "Cannot determine effective SSH configuration with sshd -T."
[[ -n $effective ]] || fail "Empty sshd -T output."
if grep -qiE '^[[:space:]]*allowgroups[[:space:]]' <<< "$effective"; then
  [[ $force == 1 ]] || fail "AllowGroups is set. Use --allow-users-with-groups or DOTFILES_ALLOWUSERS_FORCE=1 only if the user matches both lists."
  echo "AllowGroups override enabled. The user must match both lists."
fi

# Work relative to open directories. A user can rename files in their home
# while this runs, so never follow links or edit an existing key file as root.
install_key() {
  python3 -I - "$@" "$key" "$source_ip" > "$work/existing-source" <<'PY'
import ipaddress
import os
import re
import secrets
import stat
import sys

home, uid, gid, key, source = sys.argv[1:]
uid, gid = int(uid), int(gid)
key = os.fsencode(key)
kind, blob = key.split()[:2]
restriction = b'from="' + source.encode() + b'"' if source else b''

# Options may contain quoted spaces, escaped quotes and commas. Match only
# the actual key fields, never a blob mentioned in a comment or command.
option = rb'(?:[^" \t,]|"(?:[^"\\]|\\.)*")+'
entry = re.compile(rb'^([ \t]*)(?:(' + option + rb'(?:,' + option + rb')*)[ \t]+)?'
                   rb'(' + re.escape(kind) + rb')[ \t]+' + re.escape(blob) + rb'(?=[ \t\r\n]|$)')

# Only a single validated address from the user's file may enter sshd_config.
def existing_source(opt):
    match = re.fullmatch(rb'from="([0-9a-f:.]+(?:/[0-9]{1,3})?)"', opt, re.I)
    if match:
        address = match[1].decode()
        try:
            ipaddress.ip_network(address)
            return address
        except ValueError:
            pass
    sys.exit("Existing from= must be a single IP address or network CIDR.")

def merge(data):
    lines = data.splitlines(keepends=True)
    found = False
    sources = set()
    for i, line in enumerate(lines):
        if line.lstrip().startswith(b'#'):
            continue
        match = entry.match(line)
        if not match:
            continue
        found = True
        options = re.findall(option, match[2] or b'')
        if not source:
            sources.update(existing_source(opt) for opt in options if opt.lower().startswith(b'from='))
            continue
        updated = [restriction if opt.lower().startswith(b'from=') else opt for opt in options]
        if restriction not in updated:
            updated.insert(0, restriction)
        if options != updated:
            lines[i] = match[1] + b','.join(updated) + b' ' + line[match.start(3):]
    if len(sources) > 1:
        sys.exit("Conflicting from= restrictions for this key. Specify --from-ip.")
    if sources:
        print(sources.pop())
    if not found:
        if data and not data.endswith(b'\n'):
            lines.append(b'\n')
        lines.append((restriction + b' ' if restriction else b'') + key + b'\n')
    return b''.join(lines)

def install():
    flags = os.O_DIRECTORY | os.O_NOFOLLOW
    parent = os.open('/', flags)
    for part in home.split('/'):
        if part == '..':
            sys.exit("Refusing '..' in home path.")
        if part:
            child = os.open(part, flags, dir_fd=parent)
            os.close(parent)
            parent = child
    if os.fstat(parent).st_uid != uid:
        sys.exit("Refusing a home directory owned by another user.")
    try:
        os.mkdir('.ssh', 0o700, dir_fd=parent)
    except FileExistsError:
        pass
    directory = os.open('.ssh', flags, dir_fd=parent)
    name = 'authorized_keys'
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
    except FileNotFoundError:
        original, info = b'', None
    else:
        with os.fdopen(fd, 'rb') as stream:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                sys.exit("Refusing unsafe authorized_keys file.")
            original = stream.read()
    wanted = merge(original)
    current = os.fstat(directory)
    if (current.st_uid, current.st_gid) != (uid, gid):
        os.fchown(directory, uid, gid)
    if stat.S_IMODE(current.st_mode) != 0o700:
        os.fchmod(directory, 0o700)
    if info and original == wanted and (info.st_uid, info.st_gid, stat.S_IMODE(info.st_mode)) == (uid, gid, 0o600):
        return
    tmp = '.authorized_keys.' + secrets.token_hex(12)
    fd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600, dir_fd=directory)
    try:
        with os.fdopen(fd, 'wb') as stream:
            stream.write(wanted)
            stream.flush()
            os.fchown(fd, uid, gid)
        os.replace(tmp, name, src_dir_fd=directory, dst_dir_fd=directory)
    finally:
        try:
            os.unlink(tmp, dir_fd=directory)
        except FileNotFoundError:
            pass

try:
    install()
except OSError as exc:
    sys.exit(f"Cannot safely install .ssh/authorized_keys (symlinks refused): {exc}")
PY
}

echo "Keep this session open until you have tested a new SSH login."
if account=$(getent passwd "$user"); then
  echo "Keeping existing account $user."
else
  [[ $? == 2 ]] || fail "Cannot query the passwd database."
  adduser --disabled-password --gecos "" "$user"
  account=$(getent passwd "$user") || fail "Cannot look up the new account."
fi
IFS=: read -r login _ uid _ _ home _ <<< "$account"
[[ $login == "$user" && $uid != 0 && $home == /* && $home != / ]] || fail "Unsafe passwd entry for $user."
group=$(getent group "$user") || fail "Cannot set $user:$user ownership without a group named $user."
IFS=: read -r _ _ gid _ <<< "$group"
install_key "$home" "$uid" "$gid"
# Replace the provisional bare token before staging any drop-in changes.
if read -r existing_source < "$work/existing-source"; then
  prepare_dropin "$user@$existing_source"
fi

if (( ! changed )); then
  echo "SSH drop-in unchanged."
  exit 0
fi
install -d -m 700 -o root -g root "$backup_root"
backup=$(mktemp -d "$backup_root/$(date +%Y%m%d-%H%M%S).XXXXXXXX")
cp -a "$dropin" "$backup/"
echo "SSH drop-in backup: $backup"
staged=$(mktemp "$dropin.XXXXXXXX")
cp -p "$dropin" "$staged"
cat "$work/wanted" > "$staged"
mv -fT "$staged" "$dropin"
if ! "$sshd_bin" -t; then
  if ! cp -a "$backup/${dropin##*/}" "$staged" || ! mv -fT "$staged" "$dropin"; then
    fail "sshd -t failed and restore failed. Recover the drop-in from $backup."
  fi
  fail "sshd -t failed. Restored the previous SSH drop-in."
fi
systemctl reload ssh || fail "SSH reload failed. The validated drop-in remains installed. Keep this session open and retry systemctl reload ssh."
echo "SSH reloaded. Test a new login before closing this session."
