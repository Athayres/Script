#!/bin/bash

export DISPLAY=:0.0
export APPDIR="${APPDIR:-"$(dirname "$(realpath "$0")")"}"
export XDG_DATA_HOME="$APPDIR/apprun-hooks/.local"
export XDG_CONFIG_HOME="$APPDIR/apprun-hooks/.config"
export XDG_CACHE_HOME="$APPDIR/apprun-hooks/.cache"
export XDG_STATE_HOME="$APPDIR/apprun-hooks/.state"
export LD_LIBRARY_PATH="$APPDIR/lib:$LD_LIBRARY_PATH"
export RUNLEVEL=5

# autorização do X: pega o arquivo atual (o número muda a cada boot)
AUTH=$(ls -t /userdata/system/.serverauth.* 2>/dev/null | head -n1)
[ -z "$AUTH" ] && AUTH=/var/lib/.Xauthority
cp "$AUTH" /tmp/xauth-batocera
chmod 644 /tmp/xauth-batocera
export XAUTHORITY=/tmp/xauth-batocera

# pasta de runtime do usuário batocera
export XDG_RUNTIME_DIR=/tmp/runtime-batocera
mkdir -p "$XDG_RUNTIME_DIR"
chown batocera:batocera "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

chmod -R a+rwx /var/run/pulse
chmod -R a+rwx "$APPDIR"

pgrep -x pyrogenesis >/dev/null || su -c "$APPDIR/0ad-*.AppImage" batocera