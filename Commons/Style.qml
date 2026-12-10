pragma Singleton
import Quickshell
import QtQuick 6.11

// Sostituisce qs.Commons.Style di Omarchy con font e misure di macish.
Singleton {
    readonly property int cornerRadius: 14
    readonly property QtObject font: QtObject {
        readonly property string family: "Geist"
        readonly property int caption: 13
        readonly property int body: 15
        readonly property int subtitle: 17
    }
    function space(n) { return n }
}
