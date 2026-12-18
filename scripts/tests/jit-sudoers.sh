#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
if (( EUID != 0 )); then
  exec sudo bash "$0"
fi
fixture=$(mktemp -d "${TMPDIR:-/tmp}/.jit-sudoers.XXXXXXXX")
trap 'rm -rf "$fixture"' EXIT

# Exercise the real renderer, backup and sudoers install without apt or PAM.
# Keep $WORK literal until the extracted code runs.
# shellcheck disable=SC2016
sed -n '
  /^render() {/,/^}/p
  /^cat > .*sudoers-jit.tmpl/,/^render .*sudoers-jit.tmpl/p
  /^# ---------- backup /,/^}/p
  /^# ---------- 5\. sudoers /,/^fi$/p
' "$repo/scripts/jit-sudo-init.sh" |
  sed 's|/opt/jit-sudo-backups|$WORK/backups|g; s|/etc/sudoers.d/|$WORK/|g' > "$fixture/install"

export WORK="$fixture" AUTHELIA_BASE=https://auth.example.com AUTHELIA_HOST=auth.example.com
export JIT_USER=alice VISUDO=/usr/sbin/visudo SUDOERS_DST="$fixture/alice-jit"
install_rules() (
  # Called by the extracted install block.
  # shellcheck disable=SC2329
  note() { echo "$1"; }
  # shellcheck source=/dev/null
  source "$fixture/install"
)

install_rules
grep -Fxq 'Defaults:alice !mail_badpass' "$SUDOERS_DST"
"$VISUDO" -cf "$SUDOERS_DST"
cp "$SUDOERS_DST" "$fixture/wanted"
sed -i '/!mail_badpass/d' "$SUDOERS_DST"
cp "$SUDOERS_DST" "$fixture/old"
install_rules
cmp "$fixture/old" "$fixture"/backups/*/alice-jit
cmp "$fixture/wanted" "$SUDOERS_DST"
before=$(stat -c '%i %y' "$SUDOERS_DST")
install_rules
[[ $(stat -c '%i %y' "$SUDOERS_DST") == "$before" ]]
cmp "$fixture/old" "$fixture"/backups/*/alice-jit
echo "JIT sudoers tests passed"
