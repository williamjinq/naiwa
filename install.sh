#!/bin/bash
# Installs Naiwa's Mac side: checks what it needs, installs dependencies, puts `naiwa` on your PATH.
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "✗ $1" >&2; exit 1; }
[ "$(uname)" = Darwin ] || fail "Naiwa runs on a Mac."
# The backend's runtime (workerd) needs macOS 13.5.
IFS=. read -r major minor _ <<<"$(sw_vers -productVersion).0"
[ "$major" -gt 13 ] || { [ "$major" -eq 13 ] && [ "$minor" -ge 5 ]; } || fail "macOS 13.5 or later is needed (this is $(sw_vers -productVersion))."
command -v node >/dev/null || fail "Node.js 22.18 or later is needed: https://nodejs.org"
node -e 'const [a,b]=process.versions.node.split(".").map(Number);process.exit(a>22||(a===22&&b>=18)?0:1)' || fail "Node.js 22.18 or later is needed (this is $(node -v)): https://nodejs.org"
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
