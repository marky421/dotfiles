#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
export fixture HOME="$fixture/home" PATH="$fixture/bin:$PATH"
font_dir="$HOME/.local/share/fonts"
state_dir="$HOME/.local/state/dotfiles"
version="$state_dir/nerd-font-version"
name=SauceCodeProNerdFont-Regular.ttf
mkdir -p "$fixture/bin" "$font_dir"
echo old > "$font_dir/$name"
echo new > "$fixture/$name"
(
  cd "$fixture"
  python3 -m zipfile -c SourceCodePro.zip "$name"
  sha256sum SourceCodePro.zip > SHA-256.txt
)
cat > "$fixture/bin/curl" <<'CURL'
#!/bin/bash
set -eu
base=https://github.com/ryanoasis/nerd-fonts/releases
echo "$*" >> "$fixture/requests"
while (( $# )); do
  case $1 in
    -o) shift; output=$1 ;;
    https://*) url=$1 ;;
  esac
  shift
done
case $url in
  "$base/latest") echo "$base/tag/v9.9.9" ;;
  "$base/download/v9.9.9/SourceCodePro.zip"|"$base/download/v9.9.9/SHA-256.txt")
    cp "$fixture/${url##*/}" "$output" ;;
  *) exit 1 ;;
esac
CURL
printf '#!/bin/bash\nexit 0\n' > "$fixture/bin/fc-cache"
chmod +x "$fixture/bin/"*

# Load only the release handlers and their curl wrapper, skipping machine setup.
# shellcheck source=/dev/null
source <(sed -n '/^curl_https() {/,/^}/p; /^install_nerd_font() (/,/^)/p' "$repo/scripts/install.sh")
install_nerd_font
[[ ! -e $fixture/requests ]]
grep -Fxq unknown "$version"
grep -Fxq old "$font_dir/$name"

# shellcheck source=/dev/null
source <(sed -n '/^curl_https() {/,/^}/p; /^update_nerd_font() (/,/^)/p' "$repo/scripts/update.sh")
cp -a "$HOME" "$fixture/before"
dry_run=true update_nerd_font | grep -F 'would install v9.9.9 (stored: unknown'
diff -r "$fixture/before" "$HOME"
[[ $(grep -Fc /SourceCodePro.zip "$fixture/requests") == 0 ]]

export dry_run=false
update_nerd_font
cmp "$fixture/$name" "$font_dir/$name"
grep -Fxq old "$HOME"/.dotfiles_backup/*/fonts/"$name"
grep -Fxq v9.9.9 "$version"
cp -a "$HOME" "$fixture/updated"
update_nerd_font | grep -Fx 'up to date'
diff -r "$fixture/updated" "$HOME"
[[ $(grep -Fc /SourceCodePro.zip "$fixture/requests") == 1 ]]

# Upgrading directly without running install must refresh untracked fonts too.
rm "$version"
echo old > "$font_dir/$name"
update_nerd_font
cmp "$fixture/$name" "$font_dir/$name"
grep -Fxq v9.9.9 "$version"

# An empty marker indicates an interrupted install, even with files present.
: > "$version"
echo partial > "$font_dir/$name"
install_nerd_font
cmp "$fixture/$name" "$font_dir/$name"
grep -Fxq v9.9.9 "$version"
echo "Font version tests passed"
