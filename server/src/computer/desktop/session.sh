#!/bin/bash
# The desktop on the sandbox's screen, started by the AIO image's supervisord as the sandbox user (in place of its
# openbox, setup.sh). The window manager stays in front: supervisord restarts all of this if it exits.
export LANG=C.UTF-8 XDG_RUNTIME_DIR="/tmp/xdg-$USER"
mkdir -p "$XDG_RUNTIME_DIR"
eval "$(dbus-launch --sh-syntax)"

/opt/naiwa/settings.sh
pkill -u "$USER" -x xfce4-panel; pkill -u "$USER" -x xfdesktop; pkill -u "$USER" -x plank
xfsettsd --replace &
xfce4-panel &
xfdesktop &
plank &
# Chrome's window can be up before the dock claims its strip: maximise it again once both are there, so it fits
# between the bar and the dock.
(
  for _ in $(seq 30); do wmctrl -lx | grep -q Chromium-browser && break; sleep 1; done
  sleep 3
  wmctrl -x -r Chromium-browser -b remove,maximized_vert,maximized_horz
  wmctrl -x -r Chromium-browser -b add,maximized_vert,maximized_horz
) &
exec xfwm4 --replace
