// Pulsante nel piede del pannello rapido: da inserire nella Row dei pulsanti
// di ~/.config/quickshell/macish/ControlCenter.qml
// Task Manager (qs -c taskmanager)
MButton { icon: Quickshell.shellDir + "/icons/taskmanager-symbolic.svg"; onClicked: root.advanced(Quickshell.env("HOME") + "/.local/bin/task-manager") }
