#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
export HOME="$fixture/home" profile="$fixture/zprofile"
mkdir "$HOME"
ln -s "$repo" "$HOME/.dotfiles"

# Run bootstrap with only zprofile operations enabled, all in the fixture.
# shellcheck disable=SC2329
run_init() (
  dpkg() { echo 'Status: install ok installed'; }
  docker() { :; }
  sudo() {
    case $1 in
      */sshd|sshd) echo 'port 2222' ;;
      docker) return 1 ;;
      cat) [[ $2 == /etc/zsh/zprofile ]] && cat "$profile" ;;
      tee) [[ ${!#} != /etc/zsh/zprofile ]] || tee "${@:2:$#-2}" "$profile" ;;
    esac
  }
  export -f dpkg docker sudo
  bash "$repo/scripts/init-server.sh" 2222 nobody > "$fixture/log"
)

for line in \
  "emulate sh -c 'source /etc/profile'" \
  'source /etc/profile' '. /etc/profile' \
  '[[ -r /etc/profile ]] && source /etc/profile' \
  '[ -f /etc/profile ] && . /etc/profile' \
  'test -r /etc/profile && . /etc/profile' \
  'if [ -r /etc/profile ]; then . /etc/profile; fi' \
  $'if [ -r /etc/profile ]; then\n  source /etc/profile\nfi' \
  $'if test -r /etc/profile\nthen source /etc/profile\nfi' \
  'false || source "/etc/profile" # fallback' \
  'true; . /etc/profile' 'else . /etc/profile' 'do source /etc/profile' '{ . /etc/profile; }'; do
  echo "$line" > "$profile"
  run_init
  diff -u <(echo "$line") "$profile"
done

for line in '# source /etc/profile' 'true # && source /etc/profile' \
  "echo 'source /etc/profile'" 'echo "x; source /etc/profile"' \
  'source /etc/profile.d/x' '' missing; do
  rm -f "$profile"
  case $line in
    missing) ;;
    '') : > "$profile" ;;
    *) printf %s "$line" > "$profile" ;;
  esac
  run_init
  [[ $(grep -Fxc "# dotfiles: source /etc/profile" "$profile") == 1 ]]
  [[ $(grep -Fxc "emulate sh -c 'source /etc/profile'" "$profile") == 1 ]]
  cp "$profile" "$fixture/first"
  run_init
  cmp "$fixture/first" "$profile"
done
echo "zprofile detection tests passed"
