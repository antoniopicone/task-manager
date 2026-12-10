import QtQuick 6.11
import QtQuick.Controls.Basic
import qs.Commons

// Campo di ricerca in stile macish (sostituisce qs.Ui.TextField di Omarchy).
TextField {
    id: field
    property color foreground: Color.popups.text
    property real verticalPadding: 4
    topPadding: verticalPadding
    bottomPadding: verticalPadding
    color: foreground
    placeholderTextColor: Color.muted
    selectionColor: Color.on
    selectedTextColor: Color.onText
    font.family: Style.font.family
    leftPadding: 10
    rightPadding: 10
    verticalAlignment: TextInput.AlignVCenter
    background: Rectangle {
        radius: 8
        color: Color.card
        border.width: 1
        border.color: field.activeFocus ? Color.accent : Color.popups.border
    }
}
