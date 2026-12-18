#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
home="$fixture/home"
mkdir -p "$home" "$fixture/bin"

if (( EUID != 0 )); then
  if ! command -v unshare >/dev/null 2>&1; then
    echo "root guard tests require uid 0 or unshare (util-linux) with working user namespaces" >&2
    exit 1
  fi
  if ! unshare -r true; then
    echo "root guard tests require uid 0 or working user namespaces (unshare -r)" >&2
    exit 1
  fi
fi

# Keep a missing guard from making host changes if a script gets past startup.
cat > "$fixture/bin/sudo" <<'STUB'
#!/bin/sh
exit 97
STUB
cat > "$fixture/bin/brew" <<'STUB'
#!/bin/sh
exit 97
STUB
chmod +x "$fixture/bin/sudo" "$fixture/bin/brew"

run_as_root() {
  local script="$1" output="$fixture/output" errors="$fixture/errors"
  shift
  local -a command
  if (( EUID == 0 )); then
    command=(env HOME="$home" USER=root PATH="$fixture/bin:/usr/bin:/bin" \
      bash "$repo/scripts/$script" "$@")
  else
    command=(unshare -r env HOME="$home" USER=root PATH="$fixture/bin:/usr/bin:/bin" \
      bash "$repo/scripts/$script" "$@")
  fi
  local status=0
  "${command[@]}" >"$output" 2>"$errors" || status=$?
  if (( status == 0 )); then
    echo "$script unexpectedly succeeded as root" >&2
    return 1
  fi
  if (( status != 1 )); then
    echo "$script exited with status $status as root; expected 1" >&2
    cat "$errors" >&2
    return 1
  fi
  if ! grep -Fq "$script: refusing to run as root. Run it as your normal user; it uses sudo where needed." "$errors"; then
    echo "$script did not print the root refusal to stderr" >&2
    cat "$errors" >&2
    return 1
  fi
  [[ -z $(find "$home" -mindepth 1 -print -quit) ]]
}

run_as_root install.sh
run_as_root init-server.sh 2222 tester
run_as_root init-mac-personal.sh
run_as_root init-mac-work.sh
run_as_root update.sh

# Help remains usable without root on scripts that already support it.
bash "$repo/scripts/init-server.sh" --help >/dev/null
bash "$repo/scripts/update.sh" --help >/dev/null

echo "Root guard tests passed"
