#!/bin/sh
# Motore di memoria (governor) come servizio, senza interfaccia: task-manager-governor.service.
# La pausa automatica delle app è attiva solo se «Watchdog» è acceso nelle impostazioni.
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PREFS="$HOME/.local/state/omarchy-task-manager/prefs.json"
if ! grep -q '"watchdog":[[:space:]]*true' "$PREFS" 2>/dev/null; then
  export TM_MAX_FREEZE=0 TM_CRIT_CPU_PCT=0
fi
exec "$DIR/task-manager-launch.sh" watch
