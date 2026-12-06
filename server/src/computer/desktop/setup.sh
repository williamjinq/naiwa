#!/bin/bash
# Build-time setup for the desktop on the sandbox's screen (template.ts): an Xfce desktop with a top bar and a
# dock in place of the AIO image's bare openbox, so stepping in looks like a computer. Runs once, as root.
set -euo pipefail
# The theme installers want a terminal and a home, which the template builder doesn't give.
export DEBIAN_FRONTEND=noninteractive TERM=xterm-256color HOME=/root USER=root

apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  xfwm4 xfce4-panel xfdesktop4 xfce4-settings xfconf xfce4-terminal thunar mousepad dbus-x11 \
  plank librsvg2-common wmctrl fonts-inter fonts-noto-cjk \
  git sassc libglib2.0-dev-bin libxml2-utils papirus-icon-theme

# Themes: WhiteSur for windows, icons and cursor (pinned commits, so a rebuild looks the same).
cd /tmp
fetch() { git init -q "$1" && git -C "$1" fetch -q --depth 1 "https://github.com/vinceliuice/$2.git" "$3" && git -C "$1" checkout -q FETCH_HEAD; }
fetch gtk WhiteSur-gtk-theme d5782652d412137e26fb8ff55b55a5572e4c6995 && (cd gtk && ./install.sh -d /usr/share/themes -c dark -t default)
fetch icons WhiteSur-icon-theme 73d8040da51a9ed74e47c7366e7e9ff437601a5c && (cd icons && ./install.sh -d /usr/share/icons -t default)
fetch cursors WhiteSur-cursors e190baf618ed95ee217d2fd45589bd309b37672b && cp -r cursors/dist /usr/share/icons/WhiteSur-cursors
mkdir -p /usr/share/backgrounds/naiwa
curl -fsSL -o /usr/share/backgrounds/naiwa/wall.jpg https://raw.githubusercontent.com/vinceliuice/WhiteSur-wallpapers/5c1d7ca20b8de0a7efe443792c19e49277262e02/1080p/WhiteSur.jpg
rm -rf gtk icons cursors
ln -sfn /usr/share/themes/WhiteSur-Dark/plank /usr/share/plank/themes/WhiteSur-Dark

# The file manager gets a plain folder, not WhiteSur's Finder face; Papirus was only needed for that one icon.
install -D -m 644 /usr/share/icons/Papirus/64x64/places/folder-blue.svg /usr/share/pixmaps/naiwa-files.svg
apt-get purge -y -qq papirus-icon-theme sassc libglib2.0-dev-bin libxml2-utils
apt-get autoremove -y -qq
apt-get clean
rm -rf /var/lib/apt/lists/*

# What the dock and the menu open. The image's own Chromium entry goes, with the window-matching index that points
# Chrome's window at it: left in, the dock shows Chrome twice.
rm -f /usr/share/applications/chromium-browser.desktop /usr/share/applications/bamf-2.index
app() {
  printf '[Desktop Entry]\nType=Application\nName=%s\nExec=%s\nIcon=%s\nStartupWMClass=%s\n' "$2" "$3" "$4" "$5" > "/usr/share/applications/naiwa-$1.desktop"
}
icons=/usr/share/icons/WhiteSur
# The dock matches a window by its instance name, which for the image's Chrome includes its profile directory.
app chrome Chrome /usr/local/bin/browser "$icons/apps/scalable/google-chrome.svg" "chromium-browser (/home/gem/.config/browser)"
app files Files thunar /usr/share/pixmaps/naiwa-files.svg Thunar
app terminal Terminal xfce4-terminal org.xfce.terminal Xfce4-terminal
app notes Notes mousepad org.xfce.mousepad Mousepad
app settings Settings xfce4-settings-manager "$icons/preferences/32/preferences.svg" Xfce4-settings-manager

# The image's supervisord starts its window manager through this script; it now starts the desktop.
install -m 755 /opt/naiwa/session.sh /opt/gem/openbox.sh
