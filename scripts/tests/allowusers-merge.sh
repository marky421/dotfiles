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
target="/etc/ssh/sshd_config.d/10-${fixture##*/}-sshd.conf"
dropin="$fixture/${target##*/}"

# These functions are exported to the bootstrap subprocess.
# shellcheck disable=SC2329
run_init() (
  export fixture target dropin HOME="$fixture/home"
  hostname() { echo "${fixture##*/}"; }
  dpkg() { echo 'Status: install ok installed'; }
  # Run the actual SSH checks and file operations, skipping unrelated setup.
  sudo() {
    case $1 in
      */sshd|sshd)
        [[ $2 != "${fail_check:-}" ]] || return 1
        command sudo "$@" -f "$fixture/sshd_config"
        ;;
      docker) return 1 ;;
      *)
        if [[ " $* " == *" $target "* ]]; then
          command sudo "${@/"$target"/"$dropin"}"
        fi
        ;;
    esac
  }
  export -f hostname dpkg sudo
  bash "$repo/scripts/init-server.sh" 2222 "$@" > "$fixture/log"
)

expect_users() {
  diff -u <(echo "AllowUsers $1") <(grep '^AllowUsers' "$dropin")
}

# Keep the requested account distinct from the names in the fixtures.
user=$(id -un)
case $user in before|mark|after|last) user=nobody ;; esac
run_init "$user"
expect_users "$user"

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

printf 'Match Address 10.0.2.8\n  AllowUsers scotty\n' | sudo tee -a "$dropin" >/dev/null
cp "$dropin" "$fixture/previous"
if run_init "$user" 2>"$fixture/error"; then
  echo "Unexpectedly replaced conditional AllowUsers" >&2
  exit 1
fi
cmp "$fixture/previous" "$dropin"

echo 'InvalidDirective yes' >> "$fixture/sshd_config"
if run_init "$user@localhost" 2>"$fixture/error"; then
  echo "Unexpected success with an invalid sshd configuration" >&2
  exit 1
fi
grep -qF 'cannot determine effective AllowUsers' "$fixture/error"
cmp "$fixture/previous" "$dropin"
echo "AllowUsers merge tests passed"
