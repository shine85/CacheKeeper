#!/usr/bin/env bash
set -euo pipefail

missing=()
for formula in ldid dpkg xz; do
  if ! brew list --versions "$formula" >/dev/null 2>&1; then
    missing+=("$formula")
  fi
done

if [ "${#missing[@]}" -gt 0 ]; then
  brew_prefix="$(brew --prefix)"
  openssl_link="$brew_prefix/bin/openssl"
  # Some Intel runner images link the old keg into bin. Only remove that
  # proven Homebrew link; keep both kegs and leave unknown paths untouched.
  if [ -L "$openssl_link" ] && [ -e "$openssl_link" ]; then
    old_prefix="$(brew --prefix openssl@1.1)"
    old_binary="$old_prefix/bin/openssl"
    if [ -L "$old_prefix" ] && [ -f "$old_binary" ] &&
       [ "$(readlink "$openssl_link")" = "$old_binary" ] &&
       [ "$openssl_link" -ef "$old_binary" ]; then
      old_keg="$(cd "$old_prefix" && pwd -P)"
      case "$old_keg" in
        "$brew_prefix"/Cellar/openssl@1.1/*)
          brew unlink openssl@1.1
          # Homebrew can return success while leaving this exact opt alias in place.
          # Revalidate after unlink because another process may have replaced it.
          if [ -L "$openssl_link" ] && [ -e "$openssl_link" ] &&
             [ "$(readlink "$openssl_link")" = "$old_binary" ] &&
             [ "$openssl_link" -ef "$old_binary" ]; then
            rm -- "$openssl_link"
          fi
          ;;
      esac
    fi
  fi
  for formula in "${missing[@]}"; do
    brew install "$formula"
  done
fi
