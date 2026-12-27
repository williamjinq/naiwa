#!/bin/bash
# Installs Naiwa's Mac side: checks what it needs, installs dependencies, puts `naiwa` on your PATH.
# From a checkout: ./install.sh. Without one, it gets the code first (into ~/naiwa-app, or $NAIWA_DIR); run it
# again to update:
#   curl -fsSL https://raw.githubusercontent.com/williamjinq/naiwa/main/install.sh | bash
set -euo pipefail

fail() { echo "✗ $1" >&2; exit 1; }
[ "$(uname)" = Darwin ] || fail "Naiwa runs on a Mac."
# The backend's runtime (workerd) needs macOS 13.5.
IFS=. read -r major minor _ <<<"$(sw_vers -productVersion).0"
[ "$major" -gt 13 ] || { [ "$major" -eq 13 ] && [ "$minor" -ge 5 ]; } || fail "macOS 13.5 or later is needed (this is $(sw_vers -productVersion))."
command -v node >/dev/null || fail "Node.js 22.18 or later is needed: https://nodejs.org"
node -e 'const [a,b]=process.versions.node.split(".").map(Number);process.exit(a>22||(a===22&&b>=18)?0:1)' || fail "Node.js 22.18 or later is needed (this is $(node -v)): https://nodejs.org"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-/nowhere/x}")" 2>/dev/null && pwd || true)"
if [ -n "$HERE" ] && [ -f "$HERE/mac/src/cli.ts" ]; then
  cd "$HERE"
else
  DIR="${NAIWA_DIR:-$HOME/naiwa-app}"
  # Without the developer tools, `git` is a stub that only opens a dialog.
  xcode-select -p >/dev/null 2>&1 || command -v brew >/dev/null || fail "git is needed. Run: xcode-select --install"
  if [ -d "$DIR/.git" ]; then
    echo "Updating ${DIR}…"
    git -C "$DIR" pull --ff-only --quiet || fail "Couldn't update $DIR (local changes?)."
  else
    [ ! -e "$DIR" ] || fail "$DIR already exists and isn't a Naiwa checkout. Set NAIWA_DIR to another folder."
    echo "Downloading Naiwa to ${DIR}…"
    git clone --quiet --depth 1 "${NAIWA_REPO:-https://github.com/williamjinq/naiwa.git}" "$DIR"
  fi
  cd "$DIR"
fi

if command -v pnpm >/dev/null; then PNPM=(pnpm); else PNPM=(npx --yes pnpm@11); fi

echo "Installing dependencies…"
(cd worker && "${PNPM[@]}" install --frozen-lockfile --config.confirmModulesPurge=false)
(cd mac && "${PNPM[@]}" install --frozen-lockfile --config.confirmModulesPurge=false)

BIN="${NAIWA_BIN:-$HOME/.local/bin}"
mkdir -p "$BIN"
printf '#!/bin/sh\nexec "%s" "%s/mac/src/cli.ts" "$@"\n' "$(command -v node)" "$PWD" >"$BIN/naiwa"
chmod +x "$BIN/naiwa"

[ -d "/Applications/Google Chrome.app" ] || echo "! Google Chrome isn't installed. Naiwa needs it to use websites: https://google.com/chrome"
echo "✓ Installed."
case ":$PATH:" in
  *":$BIN:"*) echo "Next: naiwa setup" ;;
  *) echo "Add it to your PATH:  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc && exec zsh"; echo "Then: naiwa setup" ;;
esac
