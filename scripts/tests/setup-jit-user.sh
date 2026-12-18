#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
script="$repo/scripts/setup-jit-user.sh"
if (( EUID != 0 )); then
  if output=$(bash "$script" alice --ssh-key invalid 2>&1); then
    echo "Unexpected success without root" >&2
    exit 1
  fi
  grep -q "Run as root" <<< "$output"
  exec sudo bash "$0"
fi
fixture=$(mktemp -d "${TMPDIR:-/tmp}/.jit-user.XXXXXXXX")
trap 'rm -rf "$fixture"' EXIT
export fixture TMPDIR="$fixture" PATH="$fixture/bin:$PATH"
unset DOTFILES_ALLOWUSERS_FORCE
mkdir "$fixture/bin" "$fixture/sshd_config.d"
export home="$fixture/custom-home" uid="${SUDO_UID:-0}" gid="${SUDO_GID:-0}"
main="$fixture/sshd_config"
dropin="$fixture/sshd_config.d/10-alice-sshd.conf"
keys="$home/.ssh/authorized_keys"
ip=203.0.113.10
network=2001:db8::/32

# Redirect privileged paths only in a disposable copy. A single-ID user
# namespace can exercise the same file operations with its mapped owner.
# shellcheck disable=SC2016
{
  sed -e 's|^ssh_dir=/etc/ssh$|ssh_dir="$fixture"|' \
      -e 's|^backup_root=/opt/jit-sudo-backups$|backup_root="$fixture/backups"|' \
      "$script" > "$fixture/setup"
  grep -Fxq 'ssh_dir="$fixture"' "$fixture/setup"
  grep -Fxq 'backup_root="$fixture/backups"' "$fixture/setup"
  if [[ $uid == 0 ]]; then
    sed -i 's/^install_key "\$home" "\$uid" "\$gid"$/install_key "$home" 0 "$gid"/' "$fixture/setup"
  fi
}

cat > "$fixture/bin/hostname" <<'STUB'
#!/bin/bash
[[ $# == 0 ]] && echo alice
STUB
cat > "$fixture/bin/getent" <<'STUB'
#!/bin/bash
[[ $2 == alice && -d $home ]] || exit 2
case $1 in
  passwd) echo "alice:x:${uid/#0/1}:$((gid + 1))::$home:/bin/bash" ;;
  group) echo "alice:x:$gid:" ;;
  *) exit 2 ;;
esac
STUB
cat > "$fixture/bin/adduser" <<'STUB'
#!/bin/bash
[[ $# == 4 && $1 == --disabled-password && $2 == --gecos && -z $3 && $4 == alice ]] || exit 1
mkdir "$home" || exit 1
chown "$uid:$gid" "$home"
STUB
cat > "$fixture/bin/systemctl" <<'STUB'
#!/bin/bash
[[ $* == 'reload ssh' ]] || exit 1
echo reload >> "$fixture/reloads"
[[ ! -e $fixture/fail-reload ]]
STUB
cat > "$fixture/bin/sshd" <<'STUB'
#!/bin/bash
[[ $* == -T || $* == -t ]] || exit 1
if [[ -e $fixture/fail$1 ]]; then
  cp "$fixture/sshd_config.d/10-alice-sshd.conf" "$fixture/tested"
  exit 1
fi
if [[ -x /usr/sbin/sshd ]]; then
  exec /usr/sbin/sshd "$@" -f "$fixture/sshd_config" -h "$fixture/key"
elif [[ $1 == -T ]]; then
  echo 'port 22'
  if [[ -f $fixture/sshd_config.d/groups.conf ]]; then echo 'allowgroups bob'; fi
fi
STUB
chmod +x "$fixture/bin/"*
ssh-keygen -q -t ed25519 -N '' -C alice -f "$fixture/key"
ssh-keygen -q -t ed25519 -N '' -C bob -f "$fixture/other"
key=$(cat "$fixture/key.pub")
other=$(cat "$fixture/other.pub")
inline=(alice --ssh-key "$key")
file=(alice --ssh-key-file "$fixture/key.pub")

run_setup() {
  bash "$fixture/setup" "$@" > "$fixture/log"
}

refuse() {
  local message=$1
  shift
  if run_setup "$@" 2>"$fixture/error"; then
    echo "Unexpected success, expected $message" >&2
    exit 1
  fi
  grep -qiF -- "$message" "$fixture/error" || { cat "$fixture/error" >&2; exit 1; }
}

echo "Include $fixture/sshd_config.d/*.conf" > "$main"
refuse 'drop-in' "${inline[@]}"
printf '# AllowUsers alice\nPasswordAuthentication no\n' > "$dropin"
refuse AllowUsers "${inline[@]}"
for extra in 'AllowUsers bob' 'mAtCh User bob' '  Include=alice'; do
  printf 'AllowUsers bob\n%s\n' "$extra" > "$dropin"
  cp "$dropin" "$fixture/before"
  read -r directive _ <<< "$extra"
  refuse "${directive%%=*}" "${inline[@]}"
  cmp "$fixture/before" "$dropin"
done
printf '# Match User bob\n  AllowUsers "bob#bob" alice2 bob  # alice\nPrintMotd no\n' > "$dropin"
cp "$dropin" "$fixture/before"
echo "Include $fixture/sshd_config.d/*.conf#bob" > "$main"
refuse Include "${inline[@]}"
echo "# Include $fixture/sshd_config.d/*.conf" > "$main"
refuse Include "${inline[@]}"
echo "Include $fixture/sshd_config.d/*.conf" > "$main"
echo 'AllowGroups bob' > "$fixture/sshd_config.d/groups.conf"
refuse AllowGroups "${inline[@]}"
rm "$fixture/sshd_config.d/groups.conf"
touch "$fixture/fail-T"
refuse 'sshd -T' "${inline[@]}"
rm "$fixture/fail-T"
(
  flock -n 8
  refuse 'another setup' "${inline[@]}"
) 8< "$fixture/sshd_config.d"

for user in root Alice alice. alice@bob 'alice bob' ''; do
  refuse username "$user" --ssh-key "$key"
done
for invalid in '' 'ssh-ed25519 AAAA' "ssh-rsa ${key#* }" "restrict $key" "from=\"$ip\" $key" \
  "ssh-dss ${key#* }" "$key"$'\302\205' "$key"$'\t' "$key"$'\n' "$key"$'\n'"$other"; do
  refuse key alice --ssh-key "$invalid"
done
for invalid in "$key"$'\n\n' "$key"$'\r\n' "$key"$'\n'"$other"; do
  printf %s "$invalid" > "$fixture/invalid"
  refuse key alice --ssh-key-file "$fixture/invalid"
done
printf '%s\0' "$key" > "$fixture/invalid"
refuse key alice --ssh-key-file "$fixture/invalid"
for invalid in '' "$ip\"" "$ip " "$ip," "$ip"$'\n' '203.0.113.999' "$ip/33" '2001:db8::/129' '2001:db8::%alice'; do
  refuse from-ip "${inline[@]}" --from-ip "$invalid"
done
cmp "$fixture/before" "$dropin"
[[ ! -e $home && ! -e $fixture/backups && ! -e $fixture/reloads ]]

run_setup "${file[@]}" --from-ip "$ip"
grep -qi 'session' "$fixture/log"
diff -u <(echo "from=\"$ip\" $key") "$keys"
[[ $(stat -c '%a %u:%g' "$home/.ssh") == "700 $uid:$gid" ]]
[[ $(stat -c '%a %u:%g' "$keys") == "600 $uid:$gid" ]]
diff -u <(sed "s/ bob  #/ bob alice@$ip  #/" "$fixture/before") "$dropin"
cmp "$fixture/before" "$fixture"/backups/*/"${dropin##*/}"
[[ $(stat -c '%a %u:%g' "$fixture"/backups/*) == '700 0:0' ]]
[[ $(wc -l < "$fixture/reloads") == 1 ]]

before=$(stat -c '%i %y' "$keys" "$dropin")
run_setup "${inline[@]}" --from-ip "$ip"
[[ $(stat -c '%i %y' "$keys" "$dropin") == "$before" ]]
[[ $(wc -l < "$fixture/reloads") == 1 ]]
cmp "$fixture/before" "$fixture"/backups/*/"${dropin##*/}"

cp "$keys" "$fixture/keys-before"
cp "$dropin" "$fixture/dropin-before"
run_setup "${inline[@]}"
cmp "$fixture/keys-before" "$keys"
cmp "$fixture/dropin-before" "$dropin"
[[ $(stat -c '%i %y' "$keys" "$dropin") == "$before" ]]
[[ $(wc -l < "$fixture/reloads") == 1 ]]
[[ $(find "$fixture/backups" -mindepth 1 -maxdepth 1 | wc -l) == 1 ]]

touch "$fixture/fail-t"
refuse 'sshd -t' "${inline[@]}" --from-ip "$ip"
rm "$fixture/fail-t"
[[ $(stat -c '%i %y' "$keys" "$dropin") == "$before" ]]
[[ $(wc -l < "$fixture/reloads") == 1 ]]

# A pattern list cannot safely become a single AllowUsers address.
printf 'from="%s,%s" %s\n' "$ip" "$network" "$key" > "$keys"
refuse 'existing from=' "${inline[@]}"
cmp "$fixture/dropin-before" "$dropin"

# Keep unrelated keys, comments and existing key options in place.
printf '# %s\nrestrict,from="%s" %s\n%s\n' "$key" "$ip" "$key" "$other" > "$keys"
chmod 755 "$home/.ssh"
chmod 644 "$keys"
run_setup "${file[@]}" --from-ip "$network"
diff -u <(printf '# %s\nrestrict,from="%s" %s\n%s\n' "$key" "$network" "$key" "$other") "$keys"
[[ $(stat -c %a "$home/.ssh" "$keys") == $'700\n600' ]]
cp "$keys" "$fixture/keys-before"
sed -i "s| alice@$network  #|  #|" "$dropin"
run_setup "${inline[@]}"
cmp "$fixture/keys-before" "$keys"
grep -Fxq "  AllowUsers \"bob#bob\" alice2 bob alice@$ip alice@$network  # alice" "$dropin"
run_setup alice --ssh-key "$other"
grep -Fxq "  AllowUsers \"bob#bob\" alice2 bob alice@$ip alice@$network alice  # alice" "$dropin"
[[ $(wc -l < "$fixture/reloads") == 4 ]]

echo 'AllowGroups bob' > "$fixture/sshd_config.d/groups.conf"
run_setup "${inline[@]}" --allow-users-with-groups
DOTFILES_ALLOWUSERS_FORCE=1 run_setup "${inline[@]}"
rm "$fixture/sshd_config.d/groups.conf"
[[ $(wc -l < "$fixture/reloads") == 4 ]]

ln -s . "$fixture/link"
home="$fixture/link/custom-home" refuse symlink alice --ssh-key "$other" --from-ip "$ip"
cmp "$fixture/keys-before" "$keys"
mv "$home/.ssh" "$home/saved"
ln -s saved "$home/.ssh"
refuse '.ssh' "${inline[@]}"
rm "$home/.ssh"
mv "$home/saved" "$home/.ssh"
mv "$keys" "$home/saved"
ln -s ../saved "$keys"
refuse authorized_keys "${inline[@]}"
rm "$keys"
mv "$home/saved" "$keys"

cp "$dropin" "$fixture/before"
touch "$fixture/fail-t"
refuse 'sshd -t' "${inline[@]}" --from-ip 2001:db8::
grep -Fq ' alice@2001:db8::  # alice' "$fixture/tested"
cmp "$fixture/before" "$dropin"
[[ $(wc -l < "$fixture/reloads") == 4 ]]
rm "$fixture/fail-t"
touch "$fixture/fail-reload"
refuse reload "${inline[@]}" --from-ip 2001:db8::
[[ $(wc -l < "$fixture/reloads") == 5 ]]
echo "JIT SSH user tests passed"
