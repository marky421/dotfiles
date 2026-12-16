#!/usr/bin/env bash
# Update managed checkouts, packages and verified release tools.
set -uo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=lib/brew-env.sh disable=SC1091
. "$script_dir/lib/brew-env.sh"

usage() {
  printf 'Usage: dotfiles update [--dry-run]\n       bash ~/.dotfiles/scripts/update.sh [-h|--help]\n'
}

dry_run=false
for arg in "$@"; do
  case "$arg" in
    --dry-run) dry_run=true ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown argument: %s\n' "$arg" >&2; usage >&2; exit 2 ;;
  esac
done

changed=() skipped=() errors=()
current=0
state_dir="$HOME/.local/state/dotfiles"

report() {
  local kind="$1" message="$2: $3"
  printf '%s\n' "$message"
  case "$kind" in
    changed) changed+=("$message") ;;
    skipped) skipped+=("$message") ;;
    error) errors+=("$message") ;;
    current) current=$((current + 1)) ;;
  esac
}

is_repo() {
  # Do not accidentally treat an ordinary directory inside another repo as a repo.
  [[ -e $1/.git || -L $1/.git ]] || return 1
  if ! git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    report error "${1#"$HOME/"}" 'error inspecting existing repository'
    return 2
  fi
}

clean_repo() {
  local repo="$1" label="$2" dirty
  if ! dirty=$(git -C "$repo" status --porcelain); then
    report error "$label" 'error reading worktree status'
    return 1
  fi
  if [[ -n $dirty ]]; then
    report skipped "$label" 'skipped (warning: local changes)'
    return 1
  fi
}

# Sets behind and upstream for the calling update function.
fetch_branch() {
  local repo="$1" label="$2"
  if ! git -C "$repo" fetch --quiet; then
    report error "$label" 'error fetching upstream'
    return 1
  fi
  if ! upstream=$(git -C "$repo" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null); then
    report skipped "$label" 'skipped (warning: no upstream branch)'
    return 1
  fi
  if ! behind=$(git -C "$repo" rev-list --count 'HEAD..@{u}'); then
    report error "$label" 'error comparing upstream'
    return 1
  fi
  if (( behind > 0 )) && ! git -C "$repo" merge-base --is-ancestor HEAD '@{u}'; then
    report error "$label" 'error: upstream diverged; cannot fast-forward'
    return 1
  fi
}

update_dotfiles() {
  local repo="$HOME/.dotfiles" before after modules_before modules_after behind upstream
  if is_repo "$repo"; then :; else
    if (( $? == 1 )); then report skipped dotfiles 'skipped (warning: repository missing)'; fi
    return
  fi
  clean_repo "$repo" dotfiles || return
  before=$(git -C "$repo" rev-parse HEAD) || { report error dotfiles 'error reading HEAD'; return; }
  fetch_branch "$repo" dotfiles || return
  if ! modules_before=$(git -C "$repo" submodule status --recursive); then
    report error dotfiles 'error reading submodules'; return
  fi
  if [[ $dry_run == true ]]; then
    if (( behind > 0 )); then
      report changed dotfiles "would fast-forward to $upstream and sync pinned submodules"
    elif [[ $modules_before == -* || $modules_before == *$'\n-'* || $modules_before == +* || $modules_before == *$'\n+'* ]]; then
      report changed dotfiles 'would sync pinned submodules'
    else
      report current dotfiles 'up to date'
    fi
    return
  fi
  if (( behind > 0 )) && ! git -C "$repo" merge --ff-only '@{u}' >/dev/null; then
    report error dotfiles 'error fast-forwarding'; return
  fi
  if ! git -C "$repo" submodule update --init --recursive >/dev/null; then
    report error dotfiles 'error syncing pinned submodules'; return
  fi
  after=$(git -C "$repo" rev-parse HEAD) || { report error dotfiles 'error reading updated HEAD'; return; }
  modules_after=$(git -C "$repo" submodule status --recursive) || { report error dotfiles 'error reading updated submodules'; return; }
  if [[ $before != "$after" ]]; then
    report changed dotfiles "updated ${before:0:12}..${after:0:12} (pinned submodules synced)"
  elif [[ $modules_before != "$modules_after" ]]; then
    report changed dotfiles 'updated pinned submodules'
  else
    report current dotfiles 'up to date'
  fi
}

update_omz() {
  local repo="$HOME/.oh-my-zsh" before after behind upstream
  if is_repo "$repo"; then :; else
    if (( $? == 1 )); then report skipped 'Oh My Zsh' 'skipped (not installed)'; fi
    return
  fi
  clean_repo "$repo" 'Oh My Zsh' || return
  before=$(git -C "$repo" rev-parse HEAD) || { report error 'Oh My Zsh' 'error reading HEAD'; return; }
  fetch_branch "$repo" 'Oh My Zsh' || return
  if (( behind == 0 )); then
    report current 'Oh My Zsh' 'up to date'
  elif [[ $dry_run == true ]]; then
    report changed 'Oh My Zsh' "would update to $upstream"
  elif ! ZSH="$repo" zsh -f "$repo/tools/upgrade.sh" >/dev/null; then
    report error 'Oh My Zsh' 'error running upgrade.sh'
  elif ! after=$(git -C "$repo" rev-parse HEAD); then
    report error 'Oh My Zsh' 'error reading updated HEAD'
  elif [[ $before != "$after" ]]; then
    report changed 'Oh My Zsh' "updated ${before:0:12}..${after:0:12}"
  else
    report skipped 'Oh My Zsh' 'skipped (warning: updater left HEAD unchanged)'
  fi
}

# Same stable, semver-like tags as install.sh. Compare numbers without a v prefix
# so mixed v1.2 / 1.3 tags sort correctly on both BSD and GNU systems.
newer_version() {
  local a b c x y z
  IFS=. read -r a b c <<< "${1#v}"
  IFS=. read -r x y z <<< "${2#v}"
  c=${c:-0}; z=${z:-0}
  (( 10#$a > 10#$x || (10#$a == 10#$x && 10#$b > 10#$y) ||
     (10#$a == 10#$x && 10#$b == 10#$y && 10#$c > 10#$z) ))
}

update_plugin() {
  local repo="$1" label="${1#"$HOME/"}" before after tags tag latest='' pinned='' behind upstream
  clean_repo "$repo" "$label" || return
  before=$(git -C "$repo" rev-parse HEAD) || { report error "$label" 'error reading HEAD'; return; }
  if ! git -C "$repo" fetch --quiet --tags; then
    report error "$label" 'error fetching tags'; return
  fi
  if ! git -C "$repo" symbolic-ref --quiet HEAD >/dev/null; then
    tags=$(git -C "$repo" tag --points-at HEAD) || { report error "$label" 'error reading current tags'; return; }
    while IFS= read -r tag; do
      [[ $tag =~ ^v?[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || continue
      if [[ -z $pinned ]] || newer_version "$tag" "$pinned"; then pinned=$tag; fi
    done <<< "$tags"
    if [[ -z $pinned ]]; then
      report skipped "$label" 'skipped (warning: detached HEAD without a release tag)'; return
    fi
    tags=$(git -C "$repo" tag --list) || { report error "$label" 'error listing tags'; return; }
    latest=$pinned
    while IFS= read -r tag; do
      [[ $tag =~ ^v?[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || continue
      if newer_version "$tag" "$latest"; then latest=$tag; fi
    done <<< "$tags"
    if [[ $latest == "$pinned" ]]; then
      current=$((current + 1)); return
    elif [[ $dry_run == true ]]; then
      report changed "$label" "would update $pinned..$latest"; return
    elif ! git -C "$repo" -c advice.detachedHead=false checkout --quiet --detach "refs/tags/$latest" >/dev/null; then
      report error "$label" "error checking out $latest"; return
    fi
  else
    # Already fetched with tags; avoid a second fetch.
    if ! upstream=$(git -C "$repo" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null); then
      report skipped "$label" 'skipped (warning: no upstream branch)'; return
    fi
    behind=$(git -C "$repo" rev-list --count 'HEAD..@{u}') || { report error "$label" 'error comparing upstream'; return; }
    if (( behind == 0 )); then current=$((current + 1)); return; fi
    if ! git -C "$repo" merge-base --is-ancestor HEAD '@{u}'; then
      report error "$label" 'error: upstream diverged; cannot fast-forward'; return
    elif [[ $dry_run == true ]]; then
      report changed "$label" "would fast-forward to $upstream"; return
    elif ! git -C "$repo" merge --ff-only '@{u}' >/dev/null; then
      report error "$label" 'error fast-forwarding'; return
    fi
  fi
  after=$(git -C "$repo" rev-parse HEAD) || { report error "$label" 'error reading updated HEAD'; return; }
  report changed "$label" "updated ${before:0:12}..${after:0:12}${latest:+ ($latest)}"
}

update_plugins() {
  local custom="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}" repo start=$current
  shopt -s nullglob
  for repo in "$custom"/plugins/* "$custom"/themes/* "$HOME/.fzf" "$HOME/.fzf-git.sh" \
              "$HOME"/.tmux/plugins/*; do
    # Retired plugin is intentionally left alone, even on existing machines.
    [[ $repo == "$custom/plugins/ohmyzsh-full-autoupdate" ]] && continue
    is_repo "$repo" || continue
    update_plugin "$repo"
  done
  printf 'Plugin/theme repos: %d up to date\n' "$((current - start))"
}

update_packages() {
  local outdated count outcome
  local sudo_args=()
  case "$os" in
    Darwin)
      dotfiles_brew_env || :
      if [[ $dry_run == false ]] && ! brew update --quiet >/dev/null; then
        report error packages 'error running brew update'; return
      fi
      outdated=$(brew outdated --quiet) || { report error packages 'error checking Homebrew packages'; return; }
      if [[ -z $outdated ]]; then report current packages 'up to date'; return; fi
      if [[ $dry_run == true ]]; then
        report changed packages 'would upgrade Homebrew formulae and casks'
      elif brew upgrade >/dev/null; then
        report changed packages 'updated Homebrew formulae and casks'
      else
        report error packages 'error running brew upgrade'
      fi
      ;;
    Linux)
      if ! command -v apt-get >/dev/null 2>&1; then
        report skipped packages 'skipped (apt not installed)'; return
      fi
      if [[ $dry_run == false ]]; then
        if [[ ! -t 0 ]]; then
          if ! sudo -n true 2>/dev/null; then
            report skipped packages 'skipped (warning: sudo needs a password; stdin is not a TTY)'; return
          fi
          sudo_args=(-n)
        fi
        if ! sudo ${sudo_args[@]+"${sudo_args[@]}"} DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null; then
          report error packages 'error running apt-get update'; return
        fi
      fi
      outdated=$(LC_ALL=C apt list --upgradable 2>/dev/null) || { report error packages 'error listing apt upgrades'; return; }
      count=$(printf '%s\n' "$outdated" | grep -c upgradable) || count=0
      if (( count == 0 )); then report current packages 'up to date'; return; fi
      if [[ $dry_run == true ]]; then
        report changed packages "would attempt to upgrade $count apt packages (cached indexes)"
      elif outcome=$(sudo ${sudo_args[@]+"${sudo_args[@]}"} DEBIAN_FRONTEND=noninteractive LC_ALL=C apt-get upgrade -y); then
        if [[ $outcome == '0 upgraded,'* || $outcome == *$'\n0 upgraded,'* ]]; then
          report skipped packages 'skipped (warning: apt kept back all upgradable packages)'
        else
          report changed packages "updated apt packages ($count listed as upgradable)"
        fi
      else
        report error packages 'error running apt-get upgrade'
      fi
      ;;
    *) report skipped packages "skipped (unsupported OS: $os)" ;;
  esac
}

curl_https() {
  curl --proto '=https' --proto-redir '=https' "$@"
}

# Release handlers print their result; the caller records it in the summary.
update_nerd_font() (
  local release_url tag installed='' tmp backup base suffix=0 font
  local font_dir="$HOME/.local/share/fonts" version_file="$state_dir/nerd-font-version"
  local fonts=() new_fonts=()
  shopt -s nullglob
  for font in "$font_dir"/SauceCodePro*.ttf "$font_dir"/SauceCodePro*.otf; do
    [[ -f $font || -L $font ]] && fonts+=("$font")
  done
  if [[ -f $version_file ]]; then installed=$(cat "$version_file") || exit 1; fi
  release_url=$(curl_https -fsSLI -o /dev/null -w '%{url_effective}' \
    https://github.com/ryanoasis/nerd-fonts/releases/latest) || exit 1
  tag=${release_url##*/}
  if [[ $release_url != "https://github.com/ryanoasis/nerd-fonts/releases/tag/$tag" ||
        ! $tag =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf 'error resolving latest release tag\n'; exit 1
  fi
  if [[ ! -e $version_file ]] && (( ${#fonts[@]} > 0 )); then
    # Assume fonts installed before version tracking are current.
    if [[ $dry_run == true ]]; then
      printf 'would record %s for existing fonts\n' "$tag"; exit 0
    fi
    mkdir -p "$state_dir" || exit 1
    printf '%s\n' "$tag" > "$version_file" || exit 1
    printf 'recorded %s for existing fonts\n' "$tag"; exit 0
  fi
  if [[ $installed == "$tag" ]] && (( ${#fonts[@]} > 0 )); then
    printf 'up to date\n'; exit 0
  fi
  if [[ $dry_run == true ]]; then
    printf 'would install %s (stored: %s; font files: %d)\n' "$tag" "${installed:-none}" "${#fonts[@]}"
    exit 0
  fi
  tmp=$(mktemp -d) || exit 1
  trap 'rm -rf -- "$tmp"' EXIT
  local url="https://github.com/ryanoasis/nerd-fonts/releases/download/$tag"
  curl_https -fsSL "$url/SourceCodePro.zip" -o "$tmp/SourceCodePro.zip" || exit 1
  curl_https -fsSL "$url/SHA-256.txt" -o "$tmp/SHA-256.txt" || exit 1
  cd "$tmp" || exit 1
  grep -E ' [*]?SourceCodePro\.zip$' SHA-256.txt | sha256sum -c - >/dev/null || exit 1
  # Extract first, then install only font files. Archive README/LICENSE files
  # must not overwrite unrelated user files in the shared font directory.
  unzip -oq SourceCodePro.zip -d "$tmp/fonts" || exit 1
  for font in "$tmp"/fonts/SauceCodePro*.ttf "$tmp"/fonts/SauceCodePro*.otf; do
    [[ -f $font && ! -L $font ]] && new_fonts+=("$font")
  done
  if (( ${#new_fonts[@]} == 0 )); then
    printf 'error: release archive has no SauceCodePro fonts\n'; exit 1
  fi
  mkdir -p "$state_dir" || exit 1
  if (( ${#fonts[@]} > 0 )) || [[ -e $version_file || -L $version_file ]]; then
    base="$HOME/.dotfiles_backup/$(date +%Y%m%d-%H%M%S)"
    backup=$base
    while [[ -e $backup || -L $backup ]]; do
      suffix=$((suffix + 1)); backup="$base-$suffix"
    done
    mkdir -p "$backup/fonts" || exit 1
    # Invalidate the marker before installing: after any partial failure, the
    # next run must retry even if the old marker already named this release.
    if [[ -e $version_file || -L $version_file ]]; then
      mv -- "$version_file" "$backup/nerd-font-version" || exit 1
    fi
  fi
  # An empty marker distinguishes a partial install from an unversioned one.
  : > "$version_file" || exit 1
  for font in ${fonts[@]+"${fonts[@]}"}; do mv -- "$font" "$backup/fonts/" || exit 1; done
  mkdir -p "$font_dir" || exit 1
  for font in "${new_fonts[@]}"; do cp -- "$font" "$font_dir/" || exit 1; done
  fc-cache -f >/dev/null || exit 1
  printf '%s\n' "$tag" > "$version_file" || exit 1
  printf 'updated to %s\n' "$tag"
)

update_release_tools() {
  local tool label handler result
  # Add future release handlers here. Each owns its version comparison and check.
  local release_tools=('SourceCodePro:update_nerd_font')
  if [[ $os != Linux ]]; then
    report current 'Release tools' 'managed by Homebrew'; return
  fi
  for tool in "${release_tools[@]}"; do
    label=${tool%%:*}
    handler=${tool#*:}
    if result=$("$handler"); then
      case "$result" in
        'up to date') report current "$label" "$result" ;;
        *) report changed "$label" "$result" ;;
      esac
    else
      report error "$label" "error updating verified release${result:+: $result}"
    fi
  done
}

record_last_update() (
  local tmp now
  mkdir -p "$state_dir" || exit 1
  tmp=$(mktemp "$state_dir/last-update.XXXXXX") || exit 1
  trap 'rm -f -- "$tmp"' EXIT
  now=$(date +%s) || exit 1
  printf '%s\n' "$now" > "$tmp" || exit 1
  [[ ! -d $state_dir/last-update ]] || exit 1
  mv -f -- "$tmp" "$state_dir/last-update" || exit 1
  [[ -f $state_dir/last-update && -s $state_dir/last-update ]]
)

# Parse the complete driver before updating this script's own checkout.
main() {
  local os entry
  os=$(uname) || return 1
  update_dotfiles
  update_omz
  update_plugins
  update_packages
  update_release_tools

  if [[ $dry_run == true ]]; then
    printf 'Timestamp: skipped (dry run)\n'
  elif (( ${#errors[@]} > 0 )); then
    printf 'Timestamp: skipped (errors)\n'
  elif record_last_update; then
    printf 'Timestamp: recorded\n'
  else
    report error Timestamp 'error recording last-update'
  fi

  if (( ${#changed[@]} == 0 )); then
    printf 'dotfiles update: nothing to do (everything is up to date)\n'
  else
    printf 'dotfiles update: %d changed, %d skipped, %d errors\n' "${#changed[@]}" "${#skipped[@]}" "${#errors[@]}"
  fi
  # The guarded expansions also work with empty arrays under macOS Bash 3.2 -u.
  for entry in ${changed[@]+"${changed[@]}"} ${skipped[@]+"${skipped[@]}"} ${errors[@]+"${errors[@]}"}; do
    printf '  %s\n' "$entry"
  done
  (( ${#errors[@]} == 0 ))
}

main
