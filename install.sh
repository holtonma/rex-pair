#!/bin/bash
# Install rex-pair from this checkout:
#
#   ./install.sh [--prefix DIR] [--migrate-legacy-zsh]   install or upgrade (DIR: ~/.local)
#   ./install.sh [--prefix DIR] --uninstall              remove it again
#
# Copies bin/, lib/ and share/ to DIR/lib/rex-pair (so the checkout can move or change
# afterwards), links DIR/bin/rex-pair to the copy, then runs `rex-pair install` to add the
# Claude Code hook and rule. Nothing is downloaded, and no shell startup file is edited
# (except that --migrate-legacy-zsh removes the old codex-review rex-pair zsh function).
set -euo pipefail

prefix="${PREFIX:-$HOME/.local}"
uninstall=0
setup_args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix)
      [ $# -ge 2 ] || {
        echo "install.sh: --prefix needs a folder." >&2
        exit 2
      }
      prefix="$2"
      shift
      ;;
    --migrate-legacy-zsh) setup_args+=(--migrate-legacy-zsh) ;;
    --uninstall) uninstall=1 ;;
    -h | --help)
      sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "install.sh: unknown option: $1 (see --help)" >&2
      exit 2
      ;;
  esac
  shift
done

case "$prefix" in /*) ;; *) prefix="$PWD/$prefix" ;; esac
src="$(cd "$(dirname "$0")" && pwd -P)"
app="$prefix/lib/rex-pair"
link="$prefix/bin/rex-pair"

die() {
  echo "install.sh: $*" >&2
  exit 1
}

# Only ever replace or remove our own link, never a file someone else put there.
[ ! -e "$link" ] || [ -L "$link" ] || die "$link exists and is not a link made by this installer; not touching it."

if [ "$uninstall" = 1 ]; then
  if [ -x "$link" ]; then "$link" uninstall; fi
  rm -f "$link"
  rm -rf "$app"
  echo "rex-pair removed from $prefix."
  exit 0
fi

command -v jq >/dev/null 2>&1 || die "jq is needed first: brew install jq (or apt install jq)."

# Copy to a fresh folder, then swap it in, so an upgrade never leaves half a copy.
mkdir -p "$prefix/lib" "$prefix/bin"
new="$app.new.$$"
old="$app.old.$$"
trap 'rm -rf "$new" "$old"' EXIT
rm -rf "$new"
mkdir -p "$new"
cp -R "$src/bin" "$src/lib" "$src/share" "$new/"
if [ -d "$app" ]; then mv "$app" "$old"; fi
mv "$new" "$app"
ln -sfn "$app/bin/rex-pair" "$link"
echo "rex-pair $("$link" --version | cut -d' ' -f2) installed: $link"

"$link" install ${setup_args[@]+"${setup_args[@]}"}

case ":$PATH:" in
  *":$prefix/bin:"*) ;;
  *) echo "Note: $prefix/bin is not on your PATH. Add it to type just rex-pair, or use $link." ;;
esac
