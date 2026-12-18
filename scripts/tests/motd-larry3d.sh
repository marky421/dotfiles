#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
font=$repo/scripts/fonts/larry3d.flf
logo=$fixture/logo.txt
[[ -s $font ]] || { echo "Missing $font" >&2; exit 1; }

# Run only the logo block, changing its destination and preserving BASH_SOURCE.
mkdir "$fixture/fonts"
sed -n '/^LOGO=/,/^fi$/p' "$repo/scripts/init-server.sh" |
  sed "s|^LOGO=.*|LOGO=\$fixture/logo.txt|" > "$fixture/init-server.sh"
cd /
hostname() { echo hotplate; }
sudo() {
  case $1 in
    docker)
      if [[ $2 == info ]]; then return 0; fi
      [[ $2 == run && $3 == --rm && $4 == -v &&
         $5 == "$fixture/fonts/larry3d.flf:/tmp/larry3d.flf:ro" &&
         $6 == alpine:latest && $7 == sh && $8 == -c && ${11} == hotplate ]] || return 1
      # The positional parameter must stay literal until sh runs.
      # shellcheck disable=SC2016
      [[ $9 == *'figlet -f /tmp/larry3d.flf "$1"'* ]] || return 1
      touch "$fixture/checked"
      if [[ $partial == yes ]]; then
        echo "partial banner"
        return 1
      fi
      # Run the container shell code locally with apk disabled and the mount mapped.
      (cd "$fixture" && sh -c "apk() { :; }; ${9//\/tmp\//fonts/}" "${@:10}")
      ;;
    mktemp|tee|chmod|mv|rm) "$@" ;;
    *) return 1 ;;
  esac
}

run_banner() (
  # shellcheck source=/dev/null
  source "$fixture/init-server.sh"
)

expect_failure() {
  run_banner 2>"$fixture/error"
  grep -q 'WARNING:.*Larry 3D' "$fixture/error"
  [[ ! -s $logo ]]
}

partial=yes
expect_failure
[[ ! -e $fixture/checked ]]
echo invalid > "$fixture/fonts/larry3d.flf"
expect_failure
[[ -e $fixture/checked ]]
echo "MOTD mount and failure checks passed"

if ! command -v figlet >/dev/null; then
  echo "SKIP: rendering hotplate requires local figlet"
  exit 0
fi
partial=no
# A real figlet error must not be hidden by a successful standard-font fallback.
expect_failure
cp "$font" "$fixture/fonts/larry3d.flf"
run_banner
figlet -f "$font" hotplate > "$fixture/expected"
figlet -f standard hotplate > "$fixture/standard"
cmp "$fixture/expected" "$logo"
if cmp -s "$fixture/standard" "$logo"; then
  echo "Unexpected standard-font banner" >&2
  exit 1
fi
echo custom > "$logo"
run_banner
grep -Fxq custom "$logo"
echo "Larry 3D rendering and existing banner checks passed"
