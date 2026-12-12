#!/usr/bin/env bash
# Shared Homebrew environment setup; source this file.

# Homebrew 5.1.15+ defaults to ask mode; older versions ignore this variable.
export HOMEBREW_NO_ASK=1

dotfiles_brew_env() {
  local brew_bin shellenv
  if command -v brew >/dev/null 2>&1; then
    return 0
  fi

  if [[ -x /opt/homebrew/bin/brew ]]; then
    brew_bin=/opt/homebrew/bin/brew
  elif [[ -x /usr/local/bin/brew ]]; then
    brew_bin=/usr/local/bin/brew
  else
    return 1
  fi

  shellenv=$("$brew_bin" shellenv) || return 1
  eval "$shellenv" || return 1
  command -v brew >/dev/null 2>&1 || return 1
  return 0
}
