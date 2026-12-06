#!/bin/bash
# Just the browser on the screen, for someone taking over from a phone (routes/screen.ts runs it as the takeover
# page opens): no top bar, no dock, no title bar. Chrome's tabs and address bar stay, so they can see where they are.
export $(tr '\0' '\n' < "/proc/$(pgrep -x xfwm4)/environ" | grep '^DBUS_SESSION_BUS_ADDRESS=')
xfconf-query -c xfwm4 -p /general/titleless_maximize --create -t bool -s true
pkill -x xfce4-panel; pkill -x plank
# Maximised again once their strips are gone, so it fills the screen.
sleep 1
wmctrl -x -r Chromium-browser -b remove,maximized_vert,maximized_horz
wmctrl -x -r Chromium-browser -b add,maximized_vert,maximized_horz
