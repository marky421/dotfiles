#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(sudo mktemp -d /etc/ssh/sshd_config.d/allowusers.XXXXXXXX)
trap 'sudo rm -rf "$fixture"' EXIT
sudo chown "$(id -un)" "$fixture"
mkdir "$fixture/home"
ln -s "$repo" "$fixture/home/.dotfiles"

# Mirror Debian's Include order without loading or changing any live drop-ins.
echo "Include $fixture/*.conf" > "$fixture/sshd_config"
export SSHD_CONFIG="$fixture/sshd_config"
unset DOTFILES_ALLOWUSERS_FORCE
target="/etc/ssh/sshd_config.d/10-${fixture##*/}-sshd.conf"
dropin="$fixture/${target##*/}"

# These functions are exported to the bootstrap subprocess.
# shellcheck disable=SC2329
run_init_args() (
  export fixture target dropin HOME="$fixture/home"
  hostname() { echo "${fixture##*/}"; }
  dpkg() { echo 'Status: install ok installed'; }
  # Run the actual SSH checks and file operations, skipping unrelated setup.
  sudo() {
    case $1 in
      */sshd|sshd)
        [[ $2 != "${fail_check:-}" ]] || return 1
        command sudo "$@" -f "$SSHD_CONFIG"
        ;;
      bash) command sudo "$@" ;;
      docker) return 1 ;;
      *)
        if [[ " $* " == *" $target "* ]]; then
          command sudo "${@/"$target"/"$dropin"}"
        fi
        ;;
    esac
  }
  export -f hostname dpkg sudo
  bash "$repo/scripts/init-server.sh" "$@" > "$fixture/log"
)

run_init() {
  run_init_args 2222 "$@"
}

expect_users() {
  diff -u <(echo "AllowUsers $1") <(grep '^AllowUsers' "$dropin")
}

expect_refusal() {
  local status=0
  cp "$dropin" "$fixture/previous"
  run_init "$@" 2>"$fixture/error" || status=$?
  if (( status != 1 )); then
    echo "Expected SSH configuration refusal, got status $status" >&2
    exit 1
  fi
  cmp "$fixture/previous" "$dropin"
}

# Keep the requested account distinct from the names in the fixtures.
user=$(id -un)
case $user in before|mark|after|last) user=nobody ;; esac
run_init "$user"
expect_users "$user"

cp "$SSHD_CONFIG" "$fixture/main"
printf 'Match User guest\n  AllowUsers guest\n' | sudo tee "$fixture/80-match.conf" >/dev/null
sudo chmod 600 "$fixture/80-match.conf"
expect_refusal "$user@localhost" --allow-users-with-groups
grep -qF "$fixture/80-match.conf" "$fixture/error"
grep -qiF 'AllowUsers' "$fixture/error"
sudo rm "$fixture/80-match.conf"

printf 'Match Address 10.0.2.8\n  dEnYgRoUpS=guests\n' >> "$SSHD_CONFIG"
expect_refusal "$user@localhost"
grep -qF "$SSHD_CONFIG" "$fixture/error"
grep -qiF 'DenyGroups' "$fixture/error"

cp "$fixture/main" "$SSHD_CONFIG"
printf 'Match User guest\n  Include %s/missing* %s/nested\n' "$fixture" "${fixture#/etc/ssh/}" >> "$SSHD_CONFIG"
echo "Include \"$fixture/[[:alpha:]]*.rules\" # access rules" > "$fixture/nested"
echo 'DenyUsers guest' > "$fixture/access.rules"
DOTFILES_ALLOWUSERS_FORCE=1 expect_refusal "$user@localhost"
grep -qF "$fixture/access.rules" "$fixture/error"
grep -qiF 'DenyUsers' "$fixture/error"
echo "Include $fixture/nested" > "$fixture/access.rules"
expect_refusal "$user@localhost"
grep -qF 'Include loop' "$fixture/error"
ln -s "$fixture/missing" "$fixture/broken.rules"
printf '  # AllowGroups guests\n  PasswordAuthentication no\n' > "$fixture/access.rules"
expect_refusal "$user@localhost"
grep -qF "$fixture/broken.rules" "$fixture/error"
rm "$fixture/broken.rules"
run_init "$user@localhost"
expect_users "$user@localhost $user"

cp "$fixture/main" "$SSHD_CONFIG"
echo 'AllowGroups admins' > "$fixture/80-groups.conf"
expect_refusal "$user"
grep -qF 'AllowGroups' "$fixture/error"
grep -qF -- '--allow-users-with-groups' "$fixture/error"
grep -qF 'DOTFILES_ALLOWUSERS_FORCE=1' "$fixture/error"
run_init_args --allow-users-with-groups 2222 "$user"
expect_users "$user $user@localhost"
grep -qF 'AllowGroups' "$fixture/log"
DOTFILES_ALLOWUSERS_FORCE=1 run_init "$user@localhost"
expect_users "$user@localhost $user"
grep -qF 'AllowGroups' "$fixture/log"
rm "$fixture/80-groups.conf"

printf 'Match Address 10.0.2.8\n  AllowUsers scotty\n' | sudo tee -a "$dropin" >/dev/null
expect_refusal "$user"
grep -qF "$dropin" "$fixture/error"

echo 'AllowUsers before mark' > "$fixture/05-before.conf"
echo 'AllowUsers mark scotty@10.0.2.8' | sudo tee "$dropin" >/dev/null
echo 'AllowUsers after' > "$fixture/90-after.conf"
echo 'AllowUsers last' >> "$fixture/sshd_config"
run_init "$user"
expect_users "$user before mark scotty@10.0.2.8 after last"
cp "$dropin" "$fixture/first"
run_init "$user"
cmp "$fixture/first" "$dropin"
grep -qF 'SSH drop-in already configured (no changes)' "$fixture/log"

fail_check=-T run_init "$user@10.0.2.8"
expect_users "$user@10.0.2.8 before mark $user scotty@10.0.2.8 after last"
echo 'AllowUsers ops*@10.0.0.0/8,!10.0.2.8' >> "$fixture/sshd_config"
SSH_ALLOWED_USER="$user,ops?@*.example.org $user" run_init
expect_users "$user ops?@*.example.org before mark $user@10.0.2.8 scotty@10.0.2.8 after last ops*@10.0.0.0/8,!10.0.2.8"

cp "$dropin" "$fixture/previous"
for invalid in "$user"$'\nPermitRootLogin yes' "$user@bad;host" "root@localhost" "missing-${fixture##*/}@localhost" ' , '; do
  if run_init "$invalid" 2>"$fixture/error"; then
    echo "Unexpectedly accepted invalid AllowUsers input" >&2
    exit 1
  fi
  cmp "$fixture/previous" "$dropin"
done

if fail_check=-t run_init "$user@localhost" 2>"$fixture/error"; then
  echo "Unexpected success after failed validation" >&2
  exit 1
fi
grep -qF 'SSH drop-in changes rolled back' "$fixture/error"
cmp "$fixture/previous" "$dropin"

printf 'Match Address 10.0.2.8\n  PasswordAuthentication no\n' | sudo tee -a "$dropin" >/dev/null
expect_refusal "$user"
grep -qF 'Match or Include' "$fixture/error"

echo 'InvalidDirective yes' >> "$fixture/sshd_config"
expect_refusal "$user@localhost"
grep -qF 'cannot determine effective AllowUsers' "$fixture/error"
echo "AllowUsers merge tests passed"
