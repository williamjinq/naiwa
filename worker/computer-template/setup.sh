#!/bin/bash
# Build-time setup for Naiwa's computer (build.mjs), on top of naiwa-desktop. Runs once, as root.
set -euo pipefail
export HOME=/root
# nb.py and live.py drive the image's own Chrome over CDP: Playwright's client only, no bundled browsers.
python3 -m pip install -q --break-system-packages playwright==1.49.1 2>/dev/null || python3 -m pip install -q playwright==1.49.1
python3 -m pip install -q --break-system-packages aiohttp==3.12.15 2>/dev/null || python3 -m pip install -q aiohttp==3.12.15
python3 -c "import playwright, aiohttp; print('playwright + aiohttp ok')"
# The browser bridge, started (and restarted) by the image's supervisord.
cp /opt/naiwa/naiwa-live.conf /opt/gem/supervisord/naiwa-live.conf
