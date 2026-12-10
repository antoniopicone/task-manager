pragma Singleton
import Quickshell
import Quickshell.Io
import QtQuick 6.11

// Sostituisce qs.Commons.Color di Omarchy con la palette di macish
// (~/.config/quickshell/macish/Theme.qml): scuro "Segnale", chiaro "Nebbia".
// L'accento è neutro: il colore resta solo per avvisi e allarmi.
Singleton {
    id: root
    property bool dark: true

    readonly property QtObject popups: QtObject {
        readonly property color background: root.dark ? "#111111" : "#E6E6E2"
        readonly property color text: root.dark ? "#EDEDE8" : "#1C1E20"
        readonly property color border: root.dark ? "#2A2A2A" : "#C9C9C3"
    }
    readonly property color accent: dark ? "#EDEDE8" : "#5E5F61"
    readonly property color warning: dark ? "#FF4A1C" : "#A9560A"
    readonly property color urgent: dark ? "#FF6B5F" : "#D0101F"
    readonly property color muted: dark ? "#8A8A85" : "#54575B"
    readonly property color card: dark ? "#1A1A1A" : "#FDFDFB"
    readonly property color cardHover: dark ? "#222222" : "#F4F4F1"
    readonly property color on: dark ? "#EDEDE8" : "#D4D4D2"
    readonly property color onText: dark ? "#0A0A0A" : "#1C1E20"

    function readScheme(line) {
        if (line.indexOf("prefer-dark") >= 0) root.dark = true;
        else if (line.indexOf("prefer-light") >= 0 || line.indexOf("default") >= 0) root.dark = false;
    }
    Process {
        command: ["gsettings", "get", "org.gnome.desktop.interface", "color-scheme"]
        running: true
        stdout: SplitParser { onRead: line => root.readScheme(line) }
    }
    Process {
        command: ["gsettings", "monitor", "org.gnome.desktop.interface", "color-scheme"]
        running: true
        stdout: SplitParser { onRead: line => root.readScheme(line) }
    }
}
