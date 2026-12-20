#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
script="$repo/scripts/jit-sudo-init.sh"
if grep -En 'PAM_PKG_VERSION|0\.1\.2-1|apt-mark|pam_authelia=' "$script"; then
  echo "Unexpected package pin or hold management" >&2
  exit 1
fi

fixture=$(mktemp -d "${TMPDIR:-/tmp}/.jit-sudo-pam-pkg.XXXXXXXX")
trap 'rm -rf "$fixture"' EXIT
sed -n '/^# ---------- 3\. pam_authelia package/,/^# ---------- 4\. PAM service/p' \
  "$script" > "$fixture/package"

cat > "$fixture/stub" <<'EOF'
#!/bin/bash
set -euo pipefail
case ${0##*/} in
  dpkg-query)
    case $2 in
      '-f=${Status}') echo "$status" ;;
      '-f=${Version}') echo 0.2.0-1 ;;
      *) exit 1 ;;
    esac ;;
  apt-cache) echo 'apt.authelia.com' ;;
  apt-get|apt-mark) echo "${0##*/} $*" >> "$calls" ;;
esac
EOF
chmod +x "$fixture/stub"
for cmd in dpkg-query apt-cache apt-get apt-mark; do
  ln -s stub "$fixture/$cmd"
done
export PATH="$fixture:$PATH" calls="$fixture/calls" repo_changed=0

check_package() (
  export status="$1"
  changed=0
  : > "$calls"
  # shellcheck disable=SC2329
  note() { echo "$1"; }
  # shellcheck source=/dev/null
  source "$fixture/package"
  [[ $changed == "$2" && $(< "$calls") == "$3" ]]
)

check_package 'unknown ok not-installed' 1 'apt-get install -y -q pam_authelia'
check_package 'deinstall ok config-files' 1 'apt-get install -y -q pam_authelia'
check_package 'install ok installed' 0 ''
check_package 'hold ok installed' 0 ''
echo "JIT pam_authelia package tests passed"
