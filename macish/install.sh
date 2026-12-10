#!/bin/sh
# Installa il Task Manager per macish nella home dell'utente (niente root).
#   ./macish/install.sh              copia app, lanciatore, voce di menu e icone
#   ./macish/install.sh --governor   abilita anche la gestione automatica della memoria
set -eu
SRC=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP="$HOME/.config/quickshell/taskmanager"

mkdir -p "$APP" "$HOME/.local/bin" "$HOME/.local/share/applications" \
  "$HOME/.local/share/icons/hicolor/scalable/apps" "$HOME/.config/systemd/user"
for f in BarWidget.qml KineticScroll.qml OmiFace.qml Shared.js UiSafety.js shell.qml \
         i18n.json LICENSE README.md Commons Ui bin; do
  [ "$SRC/$f" -ef "$APP/$f" ] && continue
  if [ -d "$SRC/$f" ]; then
    mkdir -p "$APP/$f"
    (cd "$SRC/$f" && tar --exclude=target --exclude=__pycache__ -cf - .) | (cd "$APP/$f" && tar -xf -)
  else
    cp "$SRC/$f" "$APP/$f"
  fi
done

install -m 755 "$SRC/macish/task-manager" "$HOME/.local/bin/task-manager"
sed "s|@HOME@|$HOME|" "$SRC/macish/task-manager.desktop" \
  > "$HOME/.local/share/applications/task-manager.desktop"
cp "$SRC/macish/icons/io.github.antoniopicone.TaskManager.svg" \
  "$HOME/.local/share/icons/hicolor/scalable/apps/"
if [ -d "$HOME/.config/quickshell/macish/icons" ]; then
  cp "$SRC/macish/icons/taskmanager-symbolic.svg" "$HOME/.config/quickshell/macish/icons/"
fi
cp "$SRC/macish/task-manager-governor.service" "$HOME/.config/systemd/user/"
systemctl --user daemon-reload

if [ "${1:-}" = --governor ]; then
  systemctl --user enable --now task-manager-governor.service
fi

echo "Installato. Da aggiungere a mano, se mancano:"
echo "  - regola finestra: $SRC/macish/hyprland.lua"
echo "  - pulsante nel pannello rapido: $SRC/macish/ControlCenter.snippet.qml"
