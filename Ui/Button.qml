import QtQuick 6.11
import qs.Commons

// Pulsante piatto in stile macish (sostituisce qs.Ui.Button di Omarchy).
Rectangle {
    id: btn
    property string iconText: ""
    property bool bordered: false
    signal clicked()

    implicitWidth: label.implicitWidth + 20
    implicitHeight: 26
    radius: 8
    color: ma.pressed ? Color.on : ma.containsMouse ? Color.cardHover : bordered ? Color.card : "transparent"
    border.width: bordered ? 1 : 0
    border.color: Color.popups.border

    Text {
        id: label
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: btn.iconText
        color: ma.pressed ? Color.onText : Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
    }
    MouseArea {
        id: ma
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: btn.clicked()
    }
}
