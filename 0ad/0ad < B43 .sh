#!/bin/bash

export DISPLAY=:0.0
export APPDIR="${APPDIR:-"$(dirname "$(realpath "$0")")"}" # Workaround to run
export XDG_DATA_HOME="$APPDIR/apprun-hooks/.local" #arquivos dados
export XDG_CONFIG_HOME="$APPDIR/apprun-hooks/.config" #arquivos configuracao
export XDG_CACHE_HOME="$APPDIR/apprun-hooks/.cache" #arquivos temporarios
export XDG_STATE_HOME="$APPDIR/apprun-hooks/.state" #arquivos estado-(historico e log)
export LD_LIBRARY_PATH="$APPDIR/lib:$LD_LIBRARY_PATH" #bibliotecas
export XDG_RUNTIME_DIR="$APPDIR/"
export RUNLEVEL=5


chmod -R a+x /var/run/pulse #permissao som root   
chmod -R a+r+w+x $APPDIR


 pgrep -x 0ad. > /dev/null ||  DISPLAY=:0.0 ; su -c $APPDIR/0ad-*.AppImage batocera
 



 