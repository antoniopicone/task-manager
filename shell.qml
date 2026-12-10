// Task Manager (avillagran/omarchy-task-manager) adattato a macish.
// Istanza separata:  qs -c taskmanager   (si apre con ~/.local/bin/task-manager)
import Quickshell
import QtQuick 6.11

ShellRoot {
    BarWidget {
        id: tm
        onPopupOpenChanged: popupOpen ? quit.stop() : quit.restart()
    }
    // Chiusa la finestra si esce, salvo che ci siano app in pausa. Governor e
    // watchdog restano attivi nel loro servizio (task-manager-governor).
    Timer {
        id: quit
        interval: 2000
        onTriggered: {
            if (tm.popupOpen) return;
            if (tm.frozenCount > 0) restart();
            else Qt.quit();
        }
    }
}
