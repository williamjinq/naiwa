#!/bin/bash
# The desktop's look (session.sh runs it at every start, as the sandbox user): WhiteSur dark, a translucent top
# bar with the Naiwa menu and the clock, and a dock along the bottom.
set -u
x() { xfconf-query --create "$@"; }

x -c xsettings -p /Net/ThemeName -t string -s WhiteSur-Dark
x -c xsettings -p /Net/IconThemeName -t string -s WhiteSur-dark
x -c xsettings -p /Gtk/CursorThemeName -t string -s WhiteSur-cursors
x -c xsettings -p /Gtk/CursorThemeSize -t int -s 24
x -c xsettings -p /Gtk/FontName -t string -s "Inter 10"
x -c xsettings -p /Xft/Antialias -t int -s 1
x -c xsettings -p /Xft/HintStyle -t string -s hintslight

x -c xfwm4 -p /general/theme -t string -s WhiteSur-Dark
x -c xfwm4 -p /general/title_font -t string -s "Inter Semi-Bold 10"
x -c xfwm4 -p /general/title_alignment -t string -s center
x -c xfwm4 -p /general/button_layout -t string -s "CHM|"
x -c xfwm4 -p /general/use_compositing -t bool -s true
x -c xfwm4 -p /general/workspace_count -t int -s 1
# focus.sh turns it on for a takeover.
x -c xfwm4 -p /general/titleless_maximize -t bool -s false

# xfdesktop names its wallpaper keys after the monitor, so set them once it has made them, and the usual one now.
x -c xfce4-desktop -p /backdrop/screen0/monitorscreen/workspace0/last-image -t string -s /usr/share/backgrounds/naiwa/wall.jpg
for p in $(xfconf-query -c xfce4-desktop -l | grep last-image); do xfconf-query -c xfce4-desktop -p "$p" -s /usr/share/backgrounds/naiwa/wall.jpg; done
x -c xfce4-desktop -p /desktop-icons/style -t int -s 0

xfconf-query -c xfce4-panel -p /panels -rR 2>/dev/null
xfconf-query -c xfce4-panel -p /plugins -rR 2>/dev/null
x -c xfce4-panel -p /panels -t int -s 1 -a
x -c xfce4-panel -p /panels/dark-mode -t bool -s true
x -c xfce4-panel -p /panels/panel-1/position -t string -s "p=6;x=0;y=0"
x -c xfce4-panel -p /panels/panel-1/length -t uint -s 100
x -c xfce4-panel -p /panels/panel-1/position-locked -t bool -s true
x -c xfce4-panel -p /panels/panel-1/size -t uint -s 28
x -c xfce4-panel -p /panels/panel-1/icon-size -t uint -s 16
x -c xfce4-panel -p /panels/panel-1/background-style -t uint -s 1
x -c xfce4-panel -p /panels/panel-1/background-rgba -t double -s 0.08 -t double -s 0.08 -t double -s 0.1 -t double -s 0.55
x -c xfce4-panel -p /plugins/plugin-1 -t string -s applicationsmenu
x -c xfce4-panel -p /plugins/plugin-1/button-title -t string -s " Naiwa"
x -c xfce4-panel -p /plugins/plugin-1/show-button-title -t bool -s true
x -c xfce4-panel -p /plugins/plugin-1/button-icon -t string -s /usr/share/icons/WhiteSur/apps/scalable/google-chrome.svg
x -c xfce4-panel -p /plugins/plugin-2 -t string -s windowmenu
x -c xfce4-panel -p /plugins/plugin-2/style -t uint -s 1
x -c xfce4-panel -p /plugins/plugin-3 -t string -s separator
x -c xfce4-panel -p /plugins/plugin-3/expand -t bool -s true
x -c xfce4-panel -p /plugins/plugin-3/style -t uint -s 0
x -c xfce4-panel -p /plugins/plugin-4 -t string -s systray
x -c xfce4-panel -p /plugins/plugin-5 -t string -s clock
x -c xfce4-panel -p /plugins/plugin-5/mode -t uint -s 2
x -c xfce4-panel -p /plugins/plugin-5/digital-format -t string -s "%a %b %-d  %H:%M"
x -c xfce4-panel -p /plugins/plugin-6 -t string -s separator
x -c xfce4-panel -p /plugins/plugin-6/style -t uint -s 0
x -c xfce4-panel -p /panels/panel-1/plugin-ids -t int -s 1 -t int -s 2 -t int -s 3 -t int -s 4 -t int -s 5 -t int -s 6

# The theme's panel text is dark; on the translucent bar it should be white.
mkdir -p "$HOME/.config/gtk-3.0"
cat > "$HOME/.config/gtk-3.0/gtk.css" <<'CSS'
.xfce4-panel { font-family: Inter; font-size: 10.5pt; }
.xfce4-panel label, .xfce4-panel button label { color: #ffffff; font-weight: 600; }
.xfce4-panel button { padding: 0 8px; }
CSS

launchers="$HOME/.config/plank/dock1/launchers"
mkdir -p "$launchers"
rm -f "$launchers"/*.dockitem
i=0
for a in chrome files terminal notes settings; do
  printf '[PlankDockItemPreferences]\nLauncher=file:///usr/share/applications/naiwa-%s.desktop\n' "$a" > "$launchers/$i-$a.dockitem"
  i=$((i + 1))
done
dock=net.launchpad.plank.dock.settings:/net/launchpad/plank/docks/dock1/
gsettings set $dock theme "'WhiteSur-Dark'"
gsettings set $dock zoom-enabled true
gsettings set $dock zoom-percent 160
gsettings set $dock icon-size 46
# Always shown, with its space kept clear of maximised windows.
gsettings set $dock hide-mode "'none'"
gsettings set $dock dock-items "['0-chrome.dockitem', '1-files.dockitem', '2-terminal.dockitem', '3-notes.dockitem', '4-settings.dockitem']"
