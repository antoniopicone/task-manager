// Omarchy Task Manager: freeze/resume memory-hogging apps.
// - Pill: tasks glyph + red badge (or live CPU/MEM stats, eye toggle).
// - Popup: native movable window, including across monitors.
// - Frozen apps get a grey veil exactly over their windows.
// - Process tree per app, per-row sparklines, historical CPU/RAM graph.
import QtQuick 6.11
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.Ui
import qs.Commons
import "Shared.js" as Shared
import "UiSafety.js" as UiSafety

BarWidget {
  id: root
  moduleName: "io.github.avillagran.omarchy-task-manager"

  property var apps: []
  // Foreign (system) daemons: informational section, no actions.
  property var system: []

  // The row list renders from a ListModel reconciled in place: assigning a
  // fresh array to a Repeater destroys and recreates every delegate on each
  // poll (the visible "jumps"). set()/move() keep delegates alive — CPU%
  // text and sparklines update without any re-layout flash.
  ListModel { id: appsModel }

  function reconcileApps(arr) {
    var i, j, k
    for (i = appsModel.count - 1; i >= 0; i--) {
      var pid = appsModel.get(i).pid
      var found = false
      for (k = 0; k < arr.length; k++) if (arr[k].pid === pid) { found = true; break }
      if (!found) appsModel.remove(i)
    }
    for (j = 0; j < arr.length; j++) {
      var a = arr[j]
      var idx = -1
      for (i = 0; i < appsModel.count; i++) if (appsModel.get(i).pid === a.pid) { idx = i; break }
      var roles = {
        "pid": a.pid, "name": a.name, "title": a.title || "",
        "rss_mb": a.rss_mb, "gpu_mb": a.gpu_mb || 0, "frozen": !!a.frozen, "procs": a.procs || 1,
        "windows": a.windows || 0, "unit": a.unit || ""
      }
      if (idx === -1) appsModel.append(roles)
      else {
        // Diff-first: ListModel.set() emits dataChanged even for identical
        // values, which repaints rows and can shift heights (wintitles).
        var cur = appsModel.get(idx)
        var diff = {}
        var changed = false
        for (var key in roles) {
          if (cur[key] !== roles[key]) { diff[key] = roles[key]; changed = true }
        }
        if (changed) appsModel.set(idx, diff)
      }
    }
    // Order to match arr via move() (delegate reuse, no rebuild flash).
    for (i = 0; i < arr.length && i < appsModel.count; i++) {
      if (appsModel.get(i).pid !== arr[i].pid) {
        for (j = i + 1; j < appsModel.count; j++) {
          if (appsModel.get(j).pid === arr[i].pid) { appsModel.move(j, i, 1); break }
        }
      }
    }
  }
  property var frozenWins: []
  // Veil model: the ADDRESS list (stable strings, so Variants keeps each
  // delegate across scans) plus addr -> window rect for the delegates.
  property var frozenWinAddrs: []
  property var frozenWinMap: ({})
  // pressure.default_max_ram from the engine: the RAM-adaptive watchdog
  // threshold used while the user has not set one.
  property int defaultMaxRam: 94
  property var monitors: []
  property int frozenCount: 0
  property int memAvailMb: 0
  property int memTotalMb: 0
  property int memFileCacheMb: 0
  property real memEffectiveAvailPct: 0.0
  property int memSwappiness: -1
  property real psiSome10: 0.0
  property int swapUsedMb: 0
  property bool zswapAvailable: true
  property bool zswapEnabled: true
  property bool zramBacked: false
  property var background: []
  property bool pressureCritical: false
  property string governorLevel: "calm"
  property bool govEnabled: true
  property bool govFilecacheGuard: false
  // MB/s of evicted file cache the kernel is reading back (the guard's signal).
  property real govRefaultMbS: 0
  // CPU QoS is on because the CPUs are contended (no memory pressure needed).
  property bool govCpuBusy: false
  property int govReclaimedMb: 0
  property var govLimited: []
  property var govNapped: []
  property var govLimitedByUnit: ({})
  property var govNappedByUnit: ({})
  property bool govHasEcoNap: false

  // Theme-safe alpha dimming (works on both dark and light Omarchy themes).
  function dimText(alpha) {
    return Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, alpha)
  }

  readonly property color govTint: (!root.govEnabled || root.governorProfile === "off")
                                   ? Color.muted
                                   : (root.governorLevel === "critical" ? Color.urgent
                                      : (root.governorLevel === "elevated" ? Color.warning : Color.accent))

  function govStatusSummary() {
    var parts = []
    if (root.govLimited.length > 0) {
      var limNames = []
      for (var i = 0; i < Math.min(root.govLimited.length, 2); i++) {
        var e = root.govLimited[i]
        limNames.push((e.name || e.unit) + " ≤" + root.fmtMem(e.high_mb || 0))
      }
      if (root.govLimited.length > 2) limNames.push("+" + (root.govLimited.length - 2))
      parts.push(root.tr("govLimiting") + ": " + limNames.join(", "))
    }
    if (root.govNapped.length > 0) {
      parts.push(root.trFmt(root.govHasEcoNap ? "govNapCountEco" : "govNapCount", root.govNapped.length))
    }
    if (root.govCpuBusy) {
      parts.push(root.tr("govCpuBusy"))
    }
    if (root.govFilecacheGuard) {
      parts.push(root.tr("govCacheGuard") + " (" + root.govRefaultMbS.toFixed(1) + " MB/s)")
    }
    if (parts.length > 0) {
      if (root.govReclaimedMb > 0) parts.push(root.trFmt("govReclaimed", root.fmtMem(root.govReclaimedMb)))
      return parts.join("  ·  ")
    }
    // Calm idle summary: clean file cache, zram headroom, and cumulative compressed memory.
    var calm = []
    if (root.memFileCacheMb > 0) {
      calm.push(root.tr("govCache") + " " + root.fmtMem(root.memFileCacheMb)
                + (root.govRefaultMbS >= 0.5 ? " ↻" + root.govRefaultMbS.toFixed(1) + " MB/s" : ""))
    }
    if (root.zramBacked && root.memEffectiveAvailPct > (100 - root.memUsedPct + 3)) {
      calm.push(root.trFmt("govEffFree", Math.round(root.memEffectiveAvailPct)))
    }
    if (root.govReclaimedMb > 0) {
      calm.push(root.trFmt("govReclaimed", root.fmtMem(root.govReclaimedMb)))
    }
    return calm.join("  ·  ")
  }

  function govHoverDetail() {
    var lines = []
    lines.push("PSI " + root.psiSome10.toFixed(1)
               + (root.memSwappiness >= 0 ? "  ·  swappiness " + root.memSwappiness : "")
               + "  ·  " + root.tr("govCache") + " " + root.fmtMem(root.memFileCacheMb)
               + " (↻ " + root.govRefaultMbS.toFixed(1) + " MB/s)")
    if (root.govLimited.length > 0) {
      var lim = []
      for (var i = 0; i < Math.min(root.govLimited.length, 6); i++) {
        var e = root.govLimited[i]
        lim.push((e.name || e.unit) + " ≤" + root.fmtMem(e.high_mb || 0))
      }
      lines.push(root.tr("govLimiting") + ": " + lim.join(", "))
    }
    if (root.govNapped.length > 0) {
      var nap = []
      for (var j = 0; j < Math.min(root.govNapped.length, 6); j++) {
        var n = root.govNapped[j]
        nap.push(n.name || n.unit)
      }
      lines.push(root.tr("govNapping") + ": " + nap.join(", "))
    }
    if (root.govFilecacheGuard) {
      lines.push(root.trFmt("govCacheGuardDesc", root.govRefaultMbS.toFixed(1)))
    }
    return lines.join("\n")
  }
  property real dismissedAt: 0
  // Popup visibility is SHARED across instances in memory (Shared.js). The
  // shell preloads a ghost BarWidget instance and its IpcHandler/open()
  // calls can land on the ghost (whose popup would be invisible); only the
  // owner instance renders the card.
  property bool popupOpen: false
  function writePopupState(opened) {
    Shared.setPopup(opened)
    // The light engine's watch samples per-app CPU only while this is 1.
    Quickshell.execDetached([root.binPath, "popup", opened ? "1" : "0"])
  }
  property bool pinned: false
  // Lette subito dal file: la finestra nasce già alla misura salvata, invece di
  // aprirsi a quella predefinita e stringersi quando arriva la prima lettura.
  FileView {
    id: prefsFile
    path: Quickshell.env("HOME") + "/.local/state/omarchy-task-manager/prefs.json"
    blockLoading: true
    printErrors: false
  }
  property var prefs: {
    try { return JSON.parse(prefsFile.text()) || {} } catch (e) { return {} }
  }
  property var hist: ({})
  property real cpuNow: 0.0
  property real memNow: 0.0
  property var expandedProcs: ({})
  property var suggestions: []
  property var procsRaw: ({})
  property var procsData: ({})
  property var procsQueue: []
  property int pendingProcsPid: 0
  readonly property string binDir: (typeof manifest !== 'undefined' && manifest.__sourceDir)
                                   ? manifest.__sourceDir.replace(/\/$/, '') + '/bin'
                                   : Qt.resolvedUrl("bin").toString().replace("file://", "")
  readonly property string rustPath: root.binDir + "/task-manager-launch.sh"
  readonly property string lightPath: root.binDir + "/task-manager-light.sh"
  readonly property string buildPath: root.binDir + "/task-manager-build.sh"

  // --- engines --------------------------------------------------------------
  // Light: bin/task-manager.py on the stock Python, nothing to build; it runs
  // every command from the first second. Full: the Rust engine built locally
  // from bin/task-manager-rs (offline, locked; a no-op when the binary already
  // matches the source), which adds the memory governor and keeps per-app
  // history while the card is closed. Both speak the same commands and JSON.
  // engineState: "checking" → "ready" (Rust built) | "nocargo" | "failed" |
  // "skipped" (the user keeps the light engine).
  property string engineState: "checking"
  property bool buildAsked: false
  readonly property bool lightChosen: root.pref("engine", "auto") === "light"
  readonly property bool engineFull: root.engineState === "ready" && !root.lightChosen
  readonly property bool engineReady: true
  // Long-running helpers (watch, follow) wait until the engine is settled so
  // they start once, on the engine that stays.
  readonly property bool engineSettled: root.engineState !== "checking"
  readonly property string binPath: root.engineFull ? root.rustPath : root.lightPath
  property string engineError: ""
  Process {
    id: engineBuild
    command: root.capped(16384, 900, [root.buildPath])
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.engineError = (text || "").slice(0, 16384).trim().slice(-600)
    }
    onExited: function(code) {
      root.engineState = code === 0 ? "ready" : (code === 127 ? "nocargo" : "failed")
      root.refresh()
    }
  }
  function buildEngine() {
    if (engineBuild.running) return
    root.engineState = "checking"
    root.engineError = ""
    engineBuild.running = true
  }
  // Called once the first state (and with it the saved prefs) is known: a
  // user who keeps the light engine never pays for a cargo build.
  function settleEngine() {
    if (root.buildAsked) return
    root.buildAsked = true
    if (root.lightChosen) root.engineState = "skipped"
    else root.buildEngine()
  }
  function chooseEngine(light) {
    root.setPref("engine", light ? "light" : "auto")
    if (!light && root.engineState !== "ready") root.buildEngine()
  }
  // Switching engines restarts the long-running helpers on the new one.
  onBinPathChanged: {
    if (watchProc.running) root.watchDead = true
    if (veilEventsProc.running) root.veilEventsDead = true
  }

  // --- bounded subprocess output -------------------------------------------
  // Every collected command runs under a timeout and a byte ceiling: argv
  // is passed as positional parameters (never spliced into the shell
  // program), stderr is discarded, the exit status survives the pipe, and
  // output that reaches the ceiling is rejected by clip().
  function capped(bytes, seconds, argv) {
    return ["sh", "-c", "set -o pipefail; timeout -k 1 " + seconds + " \"$@\" 2>/dev/null | head -c " + (bytes + 1),
            "sh"].concat(argv)
  }
  function clip(text, bytes) {
    var t = text || ""
    return t.length > bytes ? "" : t
  }
  readonly property int capSmall: 65536
  readonly property int capJson: 4194304

  // Process identity for every action: pid plus its kernel start time, so a
  // recycled pid can never receive a signal meant for an exited process.
  function tok(p) {
    if (!p || !(p.pid > 0)) return "0"
    return (p.start > 0) ? (p.pid + ":" + p.start) : String(p.pid)
  }

  // Values spliced into Hyprland Lua dispatch strings: only plain integers
  // and window addresses, so compositor data can never inject Lua.
  function luaInt(v) {
    var n = Math.round(Number(v))
    return isFinite(n) ? String(Math.max(-1000000, Math.min(1000000, n))) : "0"
  }
  function safeAddr(a) {
    return (/^0x[0-9a-fA-F]{1,16}$/.test(a || "")) ? a : ""
  }

  // Icon font: an EXPLICIT Nerd Font family. Qt's "monospace" alias lets
  // fontconfig hand PUA codepoints to random fallback fonts (F0EE0 rendered
  // as a cloud-upload glyph); both FiraCode NF and JetBrainsMono NF on this
  // system cover every glyph we use, but only when named explicitly.
  property string iconFont: "JetBrainsMono Nerd Font"
  // Font Awesome glyphs (F0AE/F2DB/F1B3/F013/F161...) live in FiraCode NF,
  // not JetBrainsMono — the bar pill icons use it directly, no fallback.
  property string faFont: "JetBrainsMono Nerd Font"

  // Bar pill display mode: "off" (icon only) / "numbers" / "numbers+graph".
  // Legacy boolean barStats maps to off/numbers.
  property string barMode: {
    var m = root.prefs["barMode"]
    if (m === "off" || m === "numbers" || m === "graph") return m
    return root.pref("barStats", false) ? "numbers" : "off"
  }
  function cycleBarMode() {
    var next = barMode === "off" ? "numbers" : (barMode === "numbers" ? "graph" : "off")
    setPref("barMode", next)
  }

  // Memory governor profile: auto (RAM-adaptive) / proactive / conservative / off.
  readonly property string governorProfile: {
    var p = root.prefs["governorProfile"]
    return (p === "proactive" || p === "conservative" || p === "off") ? p : "auto"
  }
  function cycleGovernorProfile() {
    var order = ["auto", "proactive", "conservative", "off"]
    setPref("governorProfile", order[(order.indexOf(root.governorProfile) + 1) % order.length])
  }

  // ANR dialog guard mode: auto (RAM-adaptive) / freeze (only while frozen/pressured) / off.
  readonly property string anrMode: {
    var m = root.prefs["anrMode"]
    return (m === "freeze" || m === "off") ? m : "auto"
  }
  function cycleAnrMode() {
    var order = ["auto", "freeze", "off"]
    setPref("anrMode", order[(order.indexOf(root.anrMode) + 1) % order.length])
  }

  // Card geometry, persisted across sessions.
  property int cardW: parseInt(root.prefs["cardW"] || "560") || 560
  property int cardH: parseInt(root.prefs["cardH"] || "640") || 640

  // Width per mode, FIXED within each mode (digits are fixed-width, so 9→10
  // never jitters). "off" shrinks to the icon so the bar packs it naturally.
  implicitWidth: barMode === "off" ? 30 : (barMode === "graph" ? 178 : 108)
  implicitHeight: barSize

  // --- i18n (same self-contained pattern as omarchy-x-panel) ---------------
  property var i18n: ({})
  property string lang: {
    var l = Quickshell.env("LANGUAGE") || Quickshell.env("LANG") || "en"
    l = l.split(":")[0].split(".")[0].split("_")[0]
    return l || "en"
  }
  function tr(k) {
    if (root.i18n[root.lang] && root.i18n[root.lang][k] !== undefined) return root.i18n[root.lang][k]
    if (root.i18n["en"] && root.i18n["en"][k] !== undefined) return root.i18n["en"][k]
    return k
  }
  function trFmt(k, a, b) {
    var s = root.tr(k)
    if (a !== undefined && s.indexOf("%1") >= 0) s = s.replace("%1", String(a))
    if (b !== undefined && s.indexOf("%2") >= 0) s = s.replace("%2", String(b))
    return s
  }
  Process {
    id: i18nLoader
    command: root.capped(262144, 5, ["head", "-c", "262145", "--", Qt.resolvedUrl("i18n.json").toString().replace("file://", "")])
    running: true
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { try { root.i18n = JSON.parse(root.clip(text, 262144) || "{}") } catch (e) {} }
    }
  }

  // Icon toggle button with an explicit monospace (Nerd Font) glyph —
  // qs.Ui Button's font has no MDI private-use glyphs (renders tofu).
  component IconBtn: Rectangle {
    id: ib
    property string glyph: ""
    property bool active: false
    property bool danger: false
    // Shown under the button on hover (right-aligned: buttons sit at the
    // card's right edge).
    property string hint: ""
    // Keyboard modifiers of the last click (SUPER+click = forced reset).
    property int mods: 0
    signal clicked()
    implicitWidth: 26
    implicitHeight: 26
    radius: 6
    z: ibMa.containsMouse ? 10 : 0
    color: danger ? Qt.rgba(Color.urgent.r, Color.urgent.g, Color.urgent.b, ibMa.containsMouse ? 0.24 : 0.16)
                  : active ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.16)
                           : ibMa.containsMouse ? Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.08)
                                                : "transparent"
    border.color: danger ? Color.urgent
                         : active ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.75)
                                  : ibMa.containsMouse ? Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.22)
                                                       : "transparent"
    border.width: 1
    Text {
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: parent.glyph
      color: parent.danger ? Color.urgent : parent.active ? Color.accent : root.dimText(ibMa.containsMouse ? 1.0 : 0.78)
      font.family: root.iconFont
      font.pixelSize: Style.font.body
    }
    MouseArea {
      id: ibMa
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: function(mouse) { ib.mods = mouse.modifiers; ib.clicked() }
    }
    Rectangle {
      visible: ibMa.containsMouse && ib.hint !== ""
      anchors.right: parent.right
      anchors.top: parent.bottom
      anchors.topMargin: 4
      width: Math.min(hintText.implicitWidth, 280) + 12
      height: hintText.implicitHeight + 8
      radius: 4
      color: Color.popups.background
      border.color: ib.danger ? Color.urgent : Color.popups.border
      border.width: 1
      Text {
        textFormat: Text.PlainText
        id: hintText
        anchors.centerIn: parent
        width: Math.min(implicitWidth, 280)
        text: ib.hint
        color: Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }
    }
  }

  // Compact row action button (pause/resume/kill): neutral at rest, lights up
  // on hover or when active (resume), keeping rows visually calm.
  component RowBtn: Rectangle {
    property string glyph: ""
    property bool danger: false
    property bool accent: false
    signal clicked()
    implicitWidth: 22
    implicitHeight: 22
    radius: 5
    Layout.alignment: Qt.AlignVCenter
    color: rbMa.containsMouse
           ? (danger ? Qt.rgba(Color.urgent.r, Color.urgent.g, Color.urgent.b, 0.18)
                     : Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.10))
           : (accent ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.16) : "transparent")
    border.color: rbMa.containsMouse
                  ? (danger ? Qt.rgba(Color.urgent.r, Color.urgent.g, Color.urgent.b, 0.75)
                            : Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.40))
                  : (accent ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.75) : "transparent")
    border.width: 1
    Text {
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: parent.glyph
      color: (parent.danger && rbMa.containsMouse) ? Color.urgent
             : parent.accent ? Color.accent
             : root.dimText(rbMa.containsMouse ? 0.95 : 0.55)
      font.family: root.iconFont
      font.pixelSize: 10
    }
    MouseArea {
      id: rbMa
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: parent.clicked()
    }
  }

  // App icon from its desktop entry; a lettered tile when there is none.
  component AppIcon: Item {
    id: ai
    property string cls: ""
    property string name: ""
    property bool dim: false
    property int size: 20
    // sopra un segmento pieno il riquadro con l'iniziale va invertito
    property bool solid: false
    implicitWidth: size
    implicitHeight: size
    Layout.alignment: Qt.AlignVCenter
    readonly property string src: { root.iconEpoch; return root.iconFor(ai.cls, ai.name) }
    Image {
      id: aiImg
      anchors.fill: parent
      source: ai.src
      sourceSize.width: ai.size * 2
      sourceSize.height: ai.size * 2
      asynchronous: true
      smooth: true
      visible: status === Image.Ready
      opacity: ai.dim ? 0.45 : 1
    }
    Rectangle {
      anchors.fill: parent
      visible: aiImg.status !== Image.Ready
      radius: 5
      color: ai.solid ? Color.popups.background
                      : Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, ai.dim ? 0.10 : 0.22)
      Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: (ai.name || "?").charAt(0).toUpperCase()
        color: Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Math.round(ai.size * 0.55)
        font.bold: true
      }
    }
  }

  // Right-aligned number column: one width in the header and every row, so
  // the CPU and RAM figures line up.
  component ValueCell: Text {
    property int cellWidth: 56
    Layout.preferredWidth: cellWidth
    Layout.minimumWidth: cellWidth
    Layout.alignment: Qt.AlignVCenter
    horizontalAlignment: Text.AlignRight
    textFormat: Text.PlainText
    font.family: Style.font.family
    font.pixelSize: Style.font.caption
    elide: Text.ElideLeft
  }

  // Small rounded verdict tag ("PAUSED", "≤1.2G", "ECO").
  component Pill: Rectangle {
    property string label: ""
    property color tint: Color.accent
    implicitWidth: pillText.implicitWidth + 10
    implicitHeight: Math.max(16, pillText.implicitHeight + 2)
    radius: height / 2
    color: Qt.rgba(tint.r, tint.g, tint.b, 0.18)
    Text {
      id: pillText
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: parent.label
      color: parent.tint
      font.family: Style.font.family
      font.pixelSize: Style.font.caption - 1
      font.bold: true
    }
  }
  component Chip: Rectangle {
    id: chip
    property string label: ""
    property bool active: false
    signal clicked()
    implicitWidth: chipText.implicitWidth + 16
    implicitHeight: 22
    radius: 11
    color: active ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.18)
                  : chipMa.containsMouse ? Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.08)
                                         : "transparent"
    border.color: active ? Color.accent : Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.25)
    border.width: 1
    Text {
      id: chipText
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: chip.label
      color: chip.active ? Color.accent : Color.popups.text
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }
    MouseArea {
      id: chipMa
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: chip.clicked()
    }
  }
  // Clickable column title; fixed trailing arrow slot keeps right-aligned
  // headers lined up over their numbers regardless of sort state.
  component ColHead: Item {
    id: ch
    property string key: ""
    property int cellWidth: 56
    property bool alignEnd: true
    Layout.preferredWidth: cellWidth
    Layout.minimumWidth: cellWidth
    implicitHeight: chLabel.implicitHeight
    RowLayout {
      anchors.fill: parent
      spacing: 2
      Item { visible: ch.alignEnd; Layout.fillWidth: true; height: 1 }
      Text {
        id: chLabel
        textFormat: Text.PlainText
        text: root.tr("col_" + ch.key)
        color: root.sortBy === ch.key ? Color.accent : root.dimText(0.58)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption - 1
        font.bold: true
      }
      Text {
        textFormat: Text.PlainText
        Layout.preferredWidth: 10
        text: root.sortBy === ch.key ? (root.sortFlipped !== (ch.key === "name") ? "▴" : "▾") : ""
        color: Color.accent
        font.family: Style.font.family
        font.pixelSize: Style.font.caption - 1
        font.bold: true
      }
      Item { visible: !ch.alignEnd; Layout.fillWidth: true; height: 1 }
    }
    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      onClicked: root.setSort(ch.key)
    }
  }

  // --- prefs (persisted via helper) ----------------------------------------
  function pref(k, dflt) {
    return root.prefs[k] !== undefined ? root.prefs[k] : dflt
  }
  function setPref(k, v) {
    var p = root.prefs
    p[k] = v
    root.prefs = Object.assign({}, p)  // reassign to trigger bindings
    var s = (typeof v === "string") ? v : (typeof v === "number") ? String(v) : (v ? "1" : "0")
    Quickshell.execDetached([root.binPath, "pref", k, s])
  }

  // Fast poll while the popup is open, any app is frozen, or a visual monitor is open.
  Timer {
    // Slow cadence is 3s (state scan costs ~30ms): the watchdog's
    // auto-freeze must surface as a veil almost immediately, not up to
    // 15s later.
    interval: (root.popupOpen || root.frozenCount > 0) ? 2000 : 3000
    repeat: true
    running: true
    onTriggered: root.refresh()
  }

  // History poll: while the popup is open, the bar shows the mini graph, OR the owner has a visual monitor open.
  Timer {
    interval: 2000
    repeat: true
    running: root.popupOpen || root.barMode === "graph"
    onTriggered: root.refreshHistory()
  }

  readonly property string activeTab: "processes"

  // Delayed refresh after an action so cgroup/compositor state settles.
  Timer {
    id: settleTimer
    interval: 700
    repeat: false
    onTriggered: root.refresh()
  }

  Process {
    id: scanProc
    // Card closed: `--brief` skips the background/system scans nobody sees
    // (the veils and the badge only need the windowed apps).
    command: root.capped(root.capJson, 10, [root.binPath, "state"].concat(root.popupOpen ? [] : ["--brief"]))
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.parseState(root.clip(text, root.capJson))
        root.settleEngine()
        if (root.rescanWanted) {
          root.rescanWanted = false
          Qt.callLater(root.refresh)
        }
      }
    }
  }

  Process {
    id: histProc
    command: root.capped(root.capJson, 10, [root.binPath, "history"])
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          root.hist = JSON.parse(root.clip(text, root.capJson) || "{}")
        } catch (e) {}
      }
    }
  }

  Process {
    id: procsProc
    command: root.capped(root.capJson, 10, [root.binPath, "procs", "0"])
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // Only touch the model when the data actually changed: assigning a
        // fresh array on every fetch rebuilds every expanded row, which
        // redraws the list and resets the scroll position.
        var pid = root.pendingProcsPid
        var raw = (root.clip(text, root.capJson) || "[]").trim()
        if (raw !== (root.procsRaw[pid] || "")) {
          var pr = root.procsRaw
          pr[pid] = raw
          root.procsRaw = pr
          var pd = root.procsData
          try {
            pd[pid] = JSON.parse(raw)
          } catch (e) {
            pd[pid] = []
          }
          root.procsData = Object.assign({}, pd)
        }
        if (root.procsQueue.length > 0) {
          var next = root.procsQueue.shift()
          root.runProcs(next)
        }
      }
    }
  }

  function runProcs(pid) {
    root.pendingProcsPid = pid
    procsProc.command = root.capped(root.capJson, 10, [root.binPath, "procs", root.tok(root.appByPid(pid))])
    procsProc.running = true
  }
  function appByPid(pid) {
    for (var i = 0; i < root.allApps.length; i++) if (root.allApps[i].pid === pid) return root.allApps[i]
    return { "pid": pid }
  }

  function fetchProcs(pid) {
    if (procsProc.running) {
      if (root.procsQueue.indexOf(pid) < 0) root.procsQueue.push(pid)
      return
    }
    root.runProcs(pid)
  }

  function toggleExpand(pid) {
    var e = root.expandedProcs
    e[pid] = !e[pid]
    root.expandedProcs = Object.assign({}, e)
    if (e[pid]) root.fetchProcs(pid)
  }

  function subRows(pid) {
    if (!root.expandedProcs[pid]) return []
    return root.procsData[pid] || []
  }

  // Latest CPU% of an app from the daemon history (top-style, can exceed
  // 100% on multicore). "" when the daemon has no series for it yet.
  function cpuFor(unit, pid) {
    var key = (unit && unit.length > 0) ? unit : ("pid" + pid)
    var h = root.hist
    if (!h || !h.apps || !h.apps[key] || !h.apps[key].cpu || h.apps[key].cpu.length === 0) return ""
    return Math.round(h.apps[key].cpu[h.apps[key].cpu.length - 1]) + "%"
  }

  // Numeric CPU for sorting (0 when no series yet).
  function cpuVal(unit, pid) {
    var key = (unit && unit.length > 0) ? unit : ("pid" + pid)
    var h = root.hist
    if (!h || !h.apps || !h.apps[key] || !h.apps[key].cpu || h.apps[key].cpu.length === 0) return 0
    return h.apps[key].cpu[h.apps[key].cpu.length - 1]
  }

  // List sort order: "ram" (default) / "cpu" / "name". Clicking the active
  // column header again flips the direction (session only).
  property string sortBy: {
    var s = root.prefs["sortBy"]
    return (s === "cpu" || s === "name") ? s : "ram"
  }
  property bool sortFlipped: false
  function cycleSort() {
    setSort(sortBy === "ram" ? "cpu" : (sortBy === "cpu" ? "name" : "ram"))
  }
  function setSort(by) {
    if (by === root.sortBy) {
      root.sortFlipped = !root.sortFlipped
    } else {
      root.sortFlipped = false
      setPref("sortBy", by)
    }
    root.applyView()
  }
  function sortRows(arr) {
    var sb = root.sortBy, flip = root.sortFlipped ? -1 : 1
    return arr.slice().sort(function(a, b) {
      var d = sb === "name" ? a.name.localeCompare(b.name)
            : sb === "cpu" ? cpuVal(b.hkey || b.unit, b.pid) - cpuVal(a.hkey || a.unit, a.pid)
            : (b.rss_mb + (b.gpu_mb || 0) + (b.swap_mb || 0)) - (a.rss_mb + (a.gpu_mb || 0) + (a.swap_mb || 0))
      return d * flip
    })
  }

  // Search box + quick filters ("all" | "paused" | "cpu" | "ram"), applied
  // to every list on the client side.
  readonly property int cpuColW: 48
  readonly property int ramColW: 66
  property string filterText: ""
  property string quickFilter: "all"
  onFilterTextChanged: root.applyView()
  onQuickFilterChanged: root.applyView()
  function rowMatches(r) {
    var q = root.filterText.trim().toLowerCase()
    if (q !== "" && (r.name + " " + (r.title || "") + " " + r.pid).toLowerCase().indexOf(q) < 0)
      return false
    if (root.quickFilter === "paused") return !!r.frozen
    if (root.quickFilter === "cpu") return cpuVal(r.hkey || r.unit, r.pid) >= 5
    if (root.quickFilter === "ram") return ((r.rss_mb || 0) + (r.gpu_mb || 0)) >= 500
    return true
  }
  property var allApps: []
  property var allBackground: []
  property var allSystem: []
  function applyView() {
    root.apps = root.sortRows(root.allApps.filter(root.rowMatches))
    root.reconcileApps(root.apps)
    root.background = root.sortRows(root.allBackground.filter(root.rowMatches))
    root.system = root.quickFilter === "all" || root.quickFilter === "ram"
                  ? root.allSystem.filter(root.rowMatches) : []
  }

  // App icons from the desktop entries (window class first, then the
  // process name); a lettered tile when no entry is found.
  property var iconCache: ({})
  property int iconEpoch: 0
  function iconFor(cls, name) {
    var key = (cls || "") + "|" + (name || "")
    if (root.iconCache[key] !== undefined) return root.iconCache[key]
    var src = ""
    var tries = [cls, cls ? cls.toLowerCase() : "", name]
    for (var i = 0; i < tries.length && src === ""; i++) {
      if (!tries[i]) continue
      var e = DesktopEntries.heuristicLookup(tries[i])
      var entryIcon = e ? UiSafety.themeName(e.icon) : ""
      var fallbackIcon = UiSafety.themeName(tries[i])
      if (entryIcon) src = Quickshell.iconPath(entryIcon, true)
      if (src === "" && fallbackIcon) src = Quickshell.iconPath(fallbackIcon, true)
    }
    // Entries load asynchronously: remember misses only once they exist.
    var cachedKeys = Object.keys(root.iconCache)
    if (cachedKeys.length >= 512) delete root.iconCache[cachedKeys[0]]
    if (src !== "" || DesktopEntries.applications.values.length > 0) root.iconCache[key] = src
    return src
  }
  Process {
    id: searchPasteProc
    command: root.capped(256, 2, ["wl-paste", "--no-newline"])
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (root.popupOpen && searchField.activeFocus) searchField.insertSafe(text)
    }
  }
  Connections {
    target: DesktopEntries.applications
    function onValuesChanged() { root.iconCache = ({}); root.iconEpoch++ }
  }

  // Value colours: semantic theme tokens (works across dark and light themes).
  function cpuColor(v) {
    return v >= 50 ? Color.urgent : v >= 15 ? Color.warning : v >= 5 ? Color.accent : Color.popups.text
  }
  // Sparkline bar colour: the CPU column's scale for that sample, so a
  // past spike reads at a glance; dimmed for frozen and system rows.
  function sparkColor(frac, muted) {
    var c = root.cpuColor(frac * 100)
    return muted ? Qt.rgba(c.r, c.g, c.b, 0.45) : c
  }
  function memColor(mb) {
    return mb >= 2048 ? Color.urgent : mb >= 1024 ? Color.warning : Color.popups.text
  }
  function usageColor(pct) {
    return pct >= 90 ? Color.urgent : pct >= 75 ? Color.warning : Color.accent
  }
  function fmtMem(mb) {
    return mb >= 1024 ? (mb / 1024).toFixed(mb >= 10240 ? 0 : 1) + " GB" : Math.round(mb) + " MB"
  }

  // Last N samples of an app's CPU series as 0..1 fractions on a fixed
  // 0-100% scale (same units as the CPU column, % of one core like top): a
  // full bar is a whole core, so rows compare and nothing rescales.
  function sparkFor(unit, pid, n) {
    var key = (unit && unit.length > 0) ? unit : ("pid" + pid)
    var h = root.hist
    if (!h || !h.apps || !h.apps[key]) return []
    var series = h.apps[key].cpu || []
    if (series.length === 0) return []
    var out = []
    var start = Math.max(0, series.length - n)
    for (var j = start; j < series.length; j++) out.push(Math.max(0, Math.min(1, series[j] / 100)))
    return out
  }

  // Avvisi chiusi con la x: nome -> quando. Su file, perché l'istanza esce
  // appena la finestra si chiude.
  FileView {
    id: hiddenSugFile
    path: Quickshell.env("HOME") + "/.local/state/omarchy-task-manager/hidden-hints.json"
    blockLoading: true
    printErrors: false
  }
  property var hiddenSug: {
    try { return JSON.parse(hiddenSugFile.text()) || {} } catch (e) { return {} }
  }
  function sugHidden(name) {
    return Date.now() - (root.hiddenSug[name] || 0) < 86400000
  }
  function hideSug(name) {
    var h = Object.assign({}, root.hiddenSug)
    h[name] = Date.now()
    root.hiddenSug = h
    hiddenSugFile.setText(JSON.stringify(h))
  }

  // Engine hints carry their numbers; the words come from i18n.json so
  // they follow the card's language. "text" is the English fallback.
  function sugText(sg) {
    if (sg.kind === "sleeper" && sg.name !== undefined)
      return root.trFmt("sugSleeper", sg.name, sg.swap_mb)
    if (sg.kind === "governor" && sg.count !== undefined)
      return root.trFmt("sugGovernor", sg.count, sg.names)
    return sg.text || ""
  }

  function parseState(text) {
    try {
      var data = JSON.parse(text)
      root.engineKind = data.engine === "python" ? "python" : "rust"
      root.allApps = data.apps || []
      // A brief scan (card closed) carries no background/system rows: keep
      // the last full lists so the card never opens on empty sections.
      if (!root.scanBrief) {
        // History key of each group: "bg:<name>" (its biggest pid changes
        // between ticks, the name doesn't; a shared scope would mix in the
        // windowed app's CPU). Matches the engines' sample_history.
        var bgRows = data.background || []
        for (var bi = 0; bi < bgRows.length; bi++)
          bgRows[bi].hkey = "bg:" + bgRows[bi].name
        root.allBackground = bgRows
        var sysRows = data.system || []
        for (var si = 0; si < sysRows.length; si++)
          sysRows[si].hkey = "sys:" + sysRows[si].name
        root.allSystem = sysRows
      }
      root.monitors = data.monitors || []
      // Workspaces currently shown on some monitor. A frozen window on a
      // HIDDEN workspace (scratchpad/special, another ws) must not get a
      // veil: there is nothing visible to cover, and the veil would map at
      // stale coords (screen center flash) or linger under the window when
      // it comes back. When the window returns to a visible ws, the scan
      // recreates the veil — a fresh map, so it lands ON TOP again.
      // An open special workspace (scratchpad) is shown too.
      var activeWs = {}
      for (var mi = 0; mi < root.monitors.length; mi++) {
        activeWs[root.monitors[mi].active_ws] = true
        if (Number.isInteger(root.monitors[mi].special_ws) && root.monitors[mi].special_ws !== 0)
          activeWs[root.monitors[mi].special_ws] = true
      }
      // A fullscreen window covers its workspace: no veil there unless the
      // fullscreen window is itself frozen (then its own veil covers it).
      var frozenAddr = {}
      for (var fi = 0; fi < root.allApps.length; fi++) {
        if (!root.allApps[fi].frozen) continue
        var fws = root.allApps[fi].wins || []
        for (var fj = 0; fj < fws.length; fj++) frozenAddr[fws[fj].addr] = true
      }
      var coveredWs = {}
      for (var mc = 0; mc < root.monitors.length; mc++) {
        var mon = root.monitors[mc]
        if (mon.fullscreen === true && !frozenAddr[mon.fs_addr])
          coveredWs[mon.active_ws] = true
      }
      var n = 0
      var fw = []
      for (var i = 0; i < root.allApps.length; i++) {
        var a = root.allApps[i]
        if (a.frozen) {
          n++
          var wins = a.wins || []
          for (var j = 0; j < wins.length; j++) {
            var w = wins[j]
            if (!w.pinned && !activeWs[w.ws])
              continue
            if (coveredWs[w.ws] || root.safeAddr(w.addr) === "")
              continue
            fw.push({
              "addr": w.addr, "x": w.x, "y": w.y, "w": w.w, "h": w.h,
              "ws": w.ws, "mon": w.mon, "pinned": w.pinned,
              "app": a.name, "pid": a.pid, "start": a.start || 0
            })
          }
        }
      }
      root.frozenCount = n
      // Assign only on real change: Variants rebuilds delegates when the
      // array identity flips, which would strobe every veil on each scan.
      if (JSON.stringify(fw) !== JSON.stringify(root.frozenWins)) {
        root.frozenWins = fw
        var addrs = [], map = {}
        for (var k = 0; k < fw.length; k++) {
          if (map[fw[k].addr]) continue
          addrs.push(fw[k].addr)
          map[fw[k].addr] = fw[k]
        }
        root.frozenWinMap = map
        if (JSON.stringify(addrs) !== JSON.stringify(root.frozenWinAddrs))
          root.frozenWinAddrs = addrs
        root.requestVeilSync(false)
      }
      if (data.mem) {
        root.memAvailMb = data.mem.avail_mb || 0
        root.memTotalMb = data.mem.total_mb || 0
        root.memFileCacheMb = data.mem.file_cache_mb || 0
        root.memEffectiveAvailPct = data.mem.effective_avail_pct || 0.0
        root.memSwappiness = (typeof data.mem.swappiness === "number") ? data.mem.swappiness : -1
        root.psiSome10 = data.mem.psi_some10 || 0.0
        root.swapUsedMb = data.mem.swap_used_mb || 0
      }
      if (data.zswap) {
        root.zswapAvailable = !!data.zswap.available
        root.zswapEnabled = !!data.zswap.enabled
        root.zramBacked = !!data.zswap.zram
      }
      if (data.pressure) {
        root.pressureCritical = !!data.pressure.critical
        var dmr = data.pressure.default_max_ram
        if (Number.isInteger(dmr) && dmr >= 50 && dmr <= 99) root.defaultMaxRam = dmr
      }
      var g = data.governor || {}
      root.governorLevel = (typeof g.level === "string") ? g.level : "calm"
      root.govEnabled = g.enabled !== false
      root.govFilecacheGuard = g.filecache_guard === true
      root.govRefaultMbS = (typeof g.refault_mb_s === "number" && isFinite(g.refault_mb_s) && g.refault_mb_s > 0)
                           ? g.refault_mb_s : 0
      root.govCpuBusy = g.cpu_busy === true
      root.govReclaimedMb = g.reclaimed_mb || 0
      var limArr = Array.isArray(g.limited) ? g.limited : []
      var napArr = Array.isArray(g.napped) ? g.napped : []
      root.govLimited = limArr
      root.govNapped = napArr
      var limMap = {}, napMap = {}, hasEc = false
      for (var li = 0; li < limArr.length; li++) {
        if (limArr[li] && limArr[li].unit) limMap[limArr[li].unit] = limArr[li]
      }
      for (var ni = 0; ni < napArr.length; ni++) {
        if (napArr[ni] && napArr[ni].unit) {
          napMap[napArr[ni].unit] = napArr[ni]
          if (napArr[ni].uclamp !== null && napArr[ni].uclamp !== undefined) hasEc = true
        }
      }
      root.govLimitedByUnit = limMap
      root.govNappedByUnit = napMap
      root.govHasEcoNap = hasEc
      root.suggestions = data.suggestions || []
      root.prefs = data.prefs || {}
      root.memUsedPct = root.memTotalMb > 0 ? Math.round((root.memTotalMb - root.memAvailMb) * 100 / root.memTotalMb) : 0
      root.swapTotalMb = data.mem ? (data.mem.swap_total_mb || 0) : 0
      root.applyView()
      if (data.now) {
        root.cpuNow = data.now.cpu || 0.0
        root.memNow = data.now.mem || 0.0
      }
      // Refresh expanded trees with fresh data (unchanged payloads are
      // dropped inside procsProc, so this does not churn the UI).
      for (var pid in root.expandedProcs) {
        if (root.expandedProcs[pid]) root.fetchProcs(parseInt(pid))
      }

      // Out-of-memory dialog: opt-in (autoOpenOnPressure). Opening a large
      // window at the worst moment adds pressure and steals focus, so by
      // default the card stays closed. Reopens after 60s if dismissed.
      if (root.pref("autoOpenOnPressure", false) === true
          && root.pressureCritical && root.frozenCount > 0
          && (Date.now() - root.dismissedAt) > 60000) {
        root.writePopupState(true)
      }
    } catch (e) {
      root.allApps = []
      root.apps = []
      root.frozenWins = []
      root.frozenWinAddrs = []
      root.frozenWinMap = {}
      root.frozenCount = 0
    }
  }

  // "rust" or "python": which engine answered the last scan.
  property string engineKind: ""
  property int memUsedPct: 0

  // Segmenti della barra RAM: {name, cls, mb, x, w, other, bg, tint}; x e w sono
  // frazioni della barra. I processi dello stesso cgroup di un'app contano con
  // l'app; gli altri senza finestra sono "in background" (bg), hanno un colore
  // proprio e compaiono nella legenda sotto la barra.
  readonly property var ramBgColors: Color.dark
      ? ["#7FB2E5", "#B7A1E8", "#74CDB4", "#E3BF72", "#E29BB5", "#A9C77A"]
      : ["#2F6492", "#654E9E", "#23715C", "#80601A", "#97456A", "#55742A"]
  readonly property var ramSegments: {
    var total = root.memTotalMb
    var used = total - root.memAvailMb
    if (total <= 0 || used <= 0) return []
    var rows = [], byKey = {}
    function add(p, isApp) {
      var key = (p.unit && p.unit.length > 0) ? p.unit : "pid" + p.pid
      var r = byKey[key]
      // due app distinte nello stesso cgroup restano separate
      if (r && isApp) { key += ":" + p.pid; r = null }
      if (!r) {
        r = byKey[key] = { name: p.name || "?", cls: p["class"] || "", mb: 0, other: false, bg: !isApp, tint: 0 }
        rows.push(r)
      }
      r.mb += p.rss_mb || 0
    }
    var i
    for (i = 0; i < root.allApps.length; i++) add(root.allApps[i], true)
    for (i = 0; i < root.allBackground.length; i++) add(root.allBackground[i], false)
    rows.sort(function(a, b) { return b.mb - a.mb })
    // soglia più bassa per il background, così la legenda dice qualcosa
    var top = rows.filter(function(r) { return r.mb >= total * (r.bg ? 0.015 : 0.025) }).slice(0, 7)
    // prima le app, poi il background
    top.sort(function(a, b) { return a.bg !== b.bg ? (a.bg ? 1 : -1) : b.mb - a.mb })
    var tint = 0
    for (i = 0; i < top.length; i++) if (top[i].bg) top[i].tint = tint++
    var sum = 0
    for (i = 0; i < top.length; i++) sum += top[i].mb
    // La memoria condivisa è contata in più processi: la somma può superare il
    // totale usato, e in quel caso i segmenti si stringono in proporzione.
    var k = sum > used ? used / sum : 1
    var x = 0
    for (i = 0; i < top.length; i++) {
      top[i].x = x
      top[i].w = top[i].mb * k / total
      x += top[i].w
    }
    var rest = used - sum * k
    if (rest > total * 0.005)
      top.push({ name: root.tr("ramOther"), cls: "", mb: rest, x: x, w: rest / total, other: true })
    return top
  }

  // Legenda: i segmenti in background, più il totale di quelli troppo piccoli
  // per averne uno.
  readonly property var ramLegend: {
    var shown = root.ramSegments.filter(function(d) { return d.bg })
    var apps = {}
    for (var i = 0; i < root.allApps.length; i++) if (root.allApps[i].unit) apps[root.allApps[i].unit] = true
    var all = 0, count = 0
    for (i = 0; i < root.allBackground.length; i++) {
      var p = root.allBackground[i]
      if (p.unit && apps[p.unit]) continue
      all += p.rss_mb || 0
      count++
    }
    var inBar = 0
    for (i = 0; i < shown.length; i++) inBar += shown[i].mb
    var out = shown.map(function(d) { return { name: d.name, mb: d.mb, tint: d.tint, rest: false } })
    if (count > shown.length && all - inBar > 0)
      out.push({ name: root.tr("ramBgRest"), mb: all - inBar, tint: -1, rest: true })
    return out
  }

  property int swapTotalMb: 0
  property bool scanBrief: false
  property bool rescanWanted: false
  function refresh() {
    // niente aggiornamenti a metà di uno scorrimento: arrivano al giro dopo
    if (listKinetic.busy) return
    if (scanProc.running) { root.rescanWanted = true; return }
    root.scanBrief = !root.popupOpen
    scanProc.running = true
  }

  function refreshHistory() {
    if (root.engineReady && !histProc.running) histProc.running = true
  }

  // `target` is the process object from the engine's JSON (pid + start).
  function action(verb, target) {
    if (!root.engineReady) return
    Quickshell.execDetached([root.binPath, verb, root.tok(target)])
    settleTimer.restart()
    // Thaw does NOT steal focus: the user clicks the window (or the row's
    // name) when THEY want it focused.
  }

  function resumeAll() {
    for (var i = 0; i < root.allApps.length; i++) {
      if (root.allApps[i].frozen) {
        root.action("thaw", root.allApps[i])
      }
    }
    settleTimer.restart()
  }

  function monInfo(name) {
    for (var i = 0; i < root.monitors.length; i++) {
      if (root.monitors[i].name === name) return root.monitors[i]
    }
    return null
  }

  function winVisible(win) {
    if (win.pinned) return true
    // Live workspace tracking: Quickshell.Hyprland updates on the SAME
    // ipc event as the compositor, so the veil sticks to its workspace
    // instantly instead of waiting for the next state poll.
    // An open special workspace on that monitor counts as visible too.
    var m = monInfo(win.mon)
    var special = m && Number.isInteger(m.special_ws) && m.special_ws !== 0 ? m.special_ws : null
    var ms = Hyprland.monitors.values
    for (var i = 0; i < ms.length; i++) {
      if (ms[i].name === win.mon) {
        if (ms[i].activeWorkspace && ms[i].activeWorkspace.id === win.ws) return true
        var ipc = ms[i].lastIpcObject
        var sw = ipc && ipc.specialWorkspace ? ipc.specialWorkspace.id : special
        return Number.isInteger(sw) && sw !== 0 && sw === win.ws
      }
    }
    if (!m) return true
    return win.ws === m.active_ws || (special !== null && win.ws === special)
  }

  // --- emergency tools: stuck windows and a stuck shell --------------------
  // Click-to-kill is Hyprland's own kill mode (xkill for Wayland): the next
  // click SIGKILLs the clicked window's process, Esc cancels. Compositor-
  // side, so it works on apps too hung to answer anything. The card is a
  // full-screen layer and would catch that click itself: close it first.
  Timer {
    id: killModeTimer
    interval: 250
    onTriggered: Quickshell.execDetached(["hyprctl", "kill"])
  }
  function killByClick() {
    root.closePopup()
    killModeTimer.restart()
  }

  // Shell reset: omarchy-restart-shell. Holding SUPER (or having pressed it
  // in the last few seconds, in case Hyprland's SUPER+drag bind eats the
  // click) turns it into the forced reset: shell, supervisor and helpers
  // SIGKILLed, then a fresh shell. The engine detaches into its own session
  // first, since this shell is the one about to die.
  property bool superHeld: false
  readonly property bool forceArmed: root.superHeld || forceArmTimer.running
  Timer {
    id: forceArmTimer
    interval: 4000
  }
  function isSuperKey(key) {
    return key === Qt.Key_Super_L || key === Qt.Key_Super_R || key === Qt.Key_Meta
  }
  function shellReset(mods) {
    var force = root.forceArmed || (mods & Qt.MetaModifier) !== 0
    root.superHeld = false
    forceArmTimer.stop()
    // Without the engine the normal reset still works: it is Omarchy's own.
    if (!root.engineReady) {
      Quickshell.execDetached(["omarchy-restart-shell"])
      return
    }
    Quickshell.execDetached(force ? [root.binPath, "shell-reset", "force"]
                                  : [root.binPath, "shell-reset"])
  }

  function closePopup() {
    root.superHeld = false
    forceArmTimer.stop()
    root.dismissedAt = Date.now()
    root.writePopupState(false)
  }

  onPopupOpenChanged: {
    if (root.popupOpen) {
      // No ownership yet? Re-probe: a dead owner instance is claimable now,
      // so the popup can actually render.
      if (!root.veilOwner) root.veilOwner = Shared.claim(root)
      root.refresh()
      root.refreshHistory()
      root.readKeybind()
      root.selIdx = (root.apps.length + root.background.length) ? 0 : -1
      Qt.callLater(function() { if (root.popupOpen) card.forceActiveFocus() })
    } else {
      root.cursorValid = false
    }
  }

  // --- keyboard navigation (Omarchy style: arrows + single-key actions) ----
  property int selIdx: -1
  // Gear panel: shortcut, watchdog thresholds, display toggles.
  property bool prefsOpen: false

  // Cursor in popup-window coordinates, for the mascot's subtle look-at.
  // Fed by the popup's full-screen hover area and the card interceptor.
  property real cursorX: 0
  property real cursorY: 0
  property bool cursorValid: false

  function ensureSelVisible() {
    if (root.selIdx < 0) return
    if (root.selIdx < root.apps.length) {
      // ListView scrolls a delegate into view natively.
      listFlick.positionViewAtIndex(root.selIdx, ListView.Contain)
      return
    }
    // Background rows live in the ListView footer (its delegate scope hides
    // bgRep from here): scrolling to the end reveals them all.
    listFlick.positionViewAtEnd()
  }

  function handleCardKey(ev) {
    if (root.isSuperKey(ev.key)) { root.superHeld = true; return }
    if (ev.key === Qt.Key_K) { root.killByClick(); ev.accepted = true; return }
    if (ev.key === Qt.Key_Slash && !root.prefsOpen && root.activeTab === "processes") { searchField.forceActiveFocus(); ev.accepted = true; return }
    if (ev.key === Qt.Key_Escape) {
      if (root.prefsOpen) { root.prefsOpen = false } else { root.closePopup() }
      ev.accepted = true; return
    }
    if (ev.key === Qt.Key_R) { root.refresh(); ev.accepted = true; return }
    if (ev.key === Qt.Key_O) {
      root.prefsOpen = !root.prefsOpen
      if (root.prefsOpen) root.readKeybind()
      ev.accepted = true; return
    }
    if (root.activeTab !== "processes") return
    if (ev.key === Qt.Key_B) { root.cycleBarMode(); ev.accepted = true; return }
    var na = root.apps.length
    var n = na + root.background.length
    if (n === 0) return
    if (ev.key === Qt.Key_Down) {
      root.selIdx = Math.min(root.selIdx + 1, n - 1)
      root.ensureSelVisible()
      ev.accepted = true
      return
    }
    if (ev.key === Qt.Key_Up) {
      root.selIdx = Math.max(root.selIdx - 1, 0)
      root.ensureSelVisible()
      ev.accepted = true
      return
    }
    if (root.selIdx < 0 || root.selIdx >= n) return
    // Background rows: pause/kill only (no window to focus, no tree).
    if (root.selIdx >= na) {
      var bg = root.background[root.selIdx - na]
      if (ev.key === Qt.Key_Space || ev.key === Qt.Key_P) {
        root.action(bg.frozen ? "thaw" : "freeze", bg)
        ev.accepted = true
      } else if (ev.key === Qt.Key_X || ev.key === Qt.Key_Delete) {
        root.action("kill", bg)
        ev.accepted = true
      }
      return
    }
    var app = root.apps[root.selIdx]
    if (ev.key === Qt.Key_Right && app.procs > 1 && !root.expandedProcs[app.pid]) {
      root.toggleExpand(app.pid); ev.accepted = true
    } else if (ev.key === Qt.Key_Left && root.expandedProcs[app.pid]) {
      root.toggleExpand(app.pid); ev.accepted = true
    } else if (ev.key === Qt.Key_Return || ev.key === Qt.Key_Enter) {
      root.action("focus", app)
      ev.accepted = true
    } else if (ev.key === Qt.Key_Space || ev.key === Qt.Key_P) {
      root.action(app.frozen ? "thaw" : "freeze", app)
      ev.accepted = true
    } else if (ev.key === Qt.Key_X || ev.key === Qt.Key_Delete) {
      root.action("kill", app)
      ev.accepted = true
    }
  }

  // Shell panel-widget protocol: `omarchy-shell shell toggle <plugin-id>`
  // finds the live bar instance and drives it via open()/close()/opened.
  readonly property bool opened: root.popupOpen
  function open() { root.writePopupState(true) }
  function close() { root.closePopup() }

  // Global IPC: direct `qs ipc call omarchy.task-manager toggle` also works
  // (the keybind uses the shell dispatch above).
  IpcHandler {
    target: "omarchy.task-manager"
    function open(): void { root.writePopupState(true) }
    function show(): void { root.writePopupState(true) }
    function close(): void { root.closePopup() }
    function hide(): void { root.closePopup() }
    function toggle(): void { root.writePopupState(!root.popupOpen) }
    function tab(name: string): void {
      root.prefsOpen = false
      root.writePopupState(true)
    }
  }

  // --- optional Hyprland additions (keybinds, veil rule) -------------------
  // Nothing is written from here. "Apply"/"Remove" open a terminal where
  // bin/task-manager-configure.sh shows the exact change to ~/.config/hypr
  // and asks first. Bind status is read back from Hyprland itself (`binds`).
  // The reset bind embeds the plugin path in a Lua string: offered only for
  // paths that need no escaping.
  readonly property bool launcherPathSafe: /^\/[A-Za-z0-9._\/+@-]+$/.test(root.binDir)
  // "Apply"/"Remove": a terminal explains what will change in the user's
  // Hyprland config and asks before touching anything
  // (bin/task-manager-configure.sh). Arguments are fixed words; the script
  // path is checked to need no quoting, since the launcher runs it via bash.
  readonly property string configurePath: root.binDir + "/task-manager-configure.sh"
  function configure(what, action) {
    if (!/^\/[A-Za-z0-9._\/+@-]+$/.test(root.configurePath)) return
    if (["show", "reset", "veil"].indexOf(what) < 0 || ["apply", "remove"].indexOf(action) < 0) return
    root.closePopup()
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation",
                             root.configurePath + " " + what + " " + action])
    bindsRecheck.count = 0
    bindsRecheck.restart()
  }
  // Pick up the result once the user answered (Hyprland reloads on change).
  Timer {
    id: bindsRecheck
    property int count: 0
    interval: 2000
    repeat: true
    onTriggered: {
      root.readKeybind()
      if (++count >= 45) stop()
    }
  }
  property bool keybindOn: false
  property bool resetKeybindOn: false
  Process {
    id: bindsProc
    command: root.capped(root.capSmall, 5, [root.binPath, "binds"])
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var b = JSON.parse(root.clip(text, root.capSmall) || "{}")
          root.keybindOn = b.show === true
          root.resetKeybindOn = b.reset === true
        } catch (e) {}
      }
    }
  }
  function readKeybind() {
    if (root.engineReady && !bindsProc.running) bindsProc.running = true
  }

  // Hyprland's "Application Not Responding" dialog is handled by the engine
  // (watch + freeze commands, anr.json): it is turned off synchronously
  // BEFORE any freeze and restored once things are calm, so it is never
  // raced from here.

  // --- owner election (in memory, Shared.js) -------------------------------
  // The shell preloads a second (ghost) BarWidget instance; without a guard
  // BOTH would paint the card and identical veils (doubled alpha) and run
  // the background helpers twice. The first live instance owns all of it;
  // when it goes away (plugin reload) the next claim hands ownership over.
  readonly property bool alive: true
  property bool veilOwner: false
  Timer {
    interval: 2000
    repeat: true
    running: !root.veilOwner
    onTriggered: root.veilOwner = Shared.claim(root)
  }
  Component.onDestruction: Shared.unregister(root)

  // Watchdog + memory governor: a child of this shell, only in the owner.
  // `--lifeline` makes the engine release every limit it set and resume
  // everything it paused as soon as the shell (its stdin) goes away.
  property bool watchDead: false
  readonly property bool watchdogOn: root.pref("watchdog", false)
  onWatchdogOnChanged: {
    if (watchProc.running) root.watchDead = true
    // il servizio legge la scelta all'avvio (dopo che la preferenza è salvata)
    governorRestart.restart()
  }
  Timer {
    id: governorRestart
    interval: 1000
    onTriggered: Quickshell.execDetached(["systemctl", "--user", "try-restart", "task-manager-governor.service"])
  }
  Process {
    id: watchProc
    running: root.veilOwner && root.engineSettled && !root.watchDead
    // Se il governor è installato come servizio, il motore è suo: qui niente.
    command: ["sh", "-c", "systemctl --user is-enabled -q task-manager-governor.service && exit 0; exec \"$@\"",
              "sh", root.binPath, "watch", "--lifeline"]
    // macish: watch gira sempre, perché raccoglie CPU e storico. A watchdog
    // spento le soglie sono a zero: misura soltanto, non mette in pausa nulla.
    environment: root.watchdogOn ? ({})
                 : ({ "TM_MAX_FREEZE": "0", "TM_CRIT_AVAIL_PCT": "0", "TM_CRIT_CPU_PCT": "0" })
    stdinEnabled: true
    onExited: {
      root.watchDead = true
      watchRestart.restart()
    }
  }
  Timer {
    id: watchRestart
    interval: 10000
    onTriggered: root.watchDead = false
  }

  // Cursor position for the veil mascots while the popup is closed (veils
  // are click-through, so no hover reaches them): poll hyprctl cursorpos.
  // Cheap (120ms) and only while something is actually frozen.
  Timer {
    id: cursorPoll
    interval: 120
    repeat: true
    running: root.frozenCount > 0 && !root.popupOpen && root.veilOwner && root.veilsOn
             && !root.pressureCritical
    onTriggered: if (!cursorPosProc.running) cursorPosProc.running = true
  }
  Process {
    id: cursorPosProc
    command: root.capped(256, 2, ["hyprctl", "cursorpos"])
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var m = /^(-?\d{1,6})[, ]+\s*(-?\d{1,6})\s*$/.exec(root.clip(text, 256))
        if (m) {
          root.cursorX = parseInt(m[1])
          root.cursorY = parseInt(m[2])
          root.cursorValid = true
        }
      }
    }
  }

  // --- Veils as REAL floating windows (compositor z-order, not a layer) ---
  // One FloatingWindow per frozen window, floated at open by the user's
  // window rule (the veil rule from the gear panel). The compositor stacks
  // veils naturally: windows opened or raised later paint OVER the veil.
  // Placement, workspace/pin following, drag-gluing and z-order all live in
  // the engine's `veil-sync`: it reads clients+monitors once, plans every
  // move and alter_zorder (no focus change, so the bar/stack never flaps),
  // sends ONE [[BATCH]] request and reports which veils sit on their window.
  // Veils need the window rule from the gear panel (Apply rule) in the
  // user's Hyprland config; without it they would open as tiled windows.
  // So they stay off until the user turns them on there.
  readonly property bool veilsOn: root.pref("veils", false) === true
  // target addr -> veil addr for veils the last veil-sync confirmed at their
  // window (same rect, workspace and pin). A result only counts for a veil
  // delegate when that sync STARTED after the delegate was created: a
  // stale result about a previous veil instance never fades a new one in.
  property var veilPlaced: ({})
  property int veilSyncGen: 0        // syncs started
  property int veilPlacedGen: 0      // the start generation of the last result
  property int veilSyncRunGen: 0     // the start generation of the running sync

  Variants {
    model: (root.veilOwner && root.veilsOn) ? root.frozenWinAddrs : []
    delegate: FloatingWindow {
      id: veilWin
      required property var modelData
      // The model is the address; the rect comes from the map so a scan
      // that only moves the window updates this delegate instead of
      // recreating it (a recreated veil would flash).
      property var win: root.frozenWinMap[modelData]
                        || ({ "addr": String(modelData), "x": 0, "y": 0, "w": 1, "h": 1, "app": "", "pid": 0, "start": 0 })
      title: "tm-veil:" + root.safeAddr(String(modelData))
      implicitWidth: Math.max(win.w, 1)
      implicitHeight: Math.max(win.h, 1)
      visible: true
      // The window itself must be transparent: its background color ignores
      // the content's opacity and would flash grey at screen center on map.
      color: "transparent"

      // Born transparent; faded in ONLY once a veil-sync run started after
      // this instance was born reports it at the frozen window's rect (the
      // engine lists only authenticated veils over windows still frozen).
      // There is no blind failsafe: a bounded retry asks for fresh syncs
      // until placement is confirmed (the regular sync timer keeps going
      // afterwards), so an unconfirmed veil never flashes in the wrong place.
      property real showAlpha: 0
      Behavior on showAlpha { NumberAnimation { duration: 120 } }
      property int bornGen: 0
      readonly property bool placedNow: root.veilPlacedGen > veilWin.bornGen
                                        && typeof root.veilPlaced[win.addr] === "string"
      onPlacedNowChanged: if (placedNow) veilWin.showAlpha = 1
      property int placeTries: 0
      Timer {
        id: veilPlaceRetry
        interval: 150
        repeat: true
        onTriggered: {
          if (veilWin.placedNow || veilWin.placeTries >= 10) {
            stop()
            return
          }
          veilWin.placeTries++
          root.requestVeilSync(true)
        }
      }
      Component.onCompleted: {
        // Wait for a FRESH confirmation of this instance: forget whatever an
        // earlier sync said about a previous veil for the same window.
        veilWin.bornGen = root.veilSyncGen
        if (root.veilPlaced[win.addr] !== undefined) {
          var copy = {}
          for (var k in root.veilPlaced) if (k !== win.addr) copy[k] = root.veilPlaced[k]
          root.veilPlaced = copy
        }
        root.requestVeilSync(true)
        veilPlaceRetry.start()
      }
      property bool hovered: false
      Component.onDestruction: if (hovered) root.veilHoverCount = Math.max(0, root.veilHoverCount - 1)

      Rectangle {
        anchors.fill: parent
        opacity: veilWin.showAlpha
        color: Qt.rgba(0.42, 0.44, 0.48, 0.55)
        border.color: Qt.rgba(1, 1, 1, 0.28)
        border.width: 1
        radius: Style.cornerRadius

        // Clicks on the veil forward focus to the frozen window (it cannot
        // respond anyway — frozen); veil-sync re-tops the veil afterwards.
        // Hover count boosts the sync cadence so drags track closely.
        MouseArea {
          anchors.fill: parent
          hoverEnabled: true
          onEntered: { veilWin.hovered = true; root.veilHoverCount++ }
          onExited: {
            veilWin.hovered = false
            root.veilHoverCount = Math.max(0, root.veilHoverCount - 1)
          }
          onPositionChanged: function(mouse) {
            root.cursorX = win.x + mouse.x
            root.cursorY = win.y + mouse.y
            root.cursorValid = true
          }
          onClicked: if (root.safeAddr(win.addr) !== "") {
            Quickshell.execDetached(["hyprctl", "dispatch",
              "hl.dsp.focus({ window = \"address:" + root.safeAddr(win.addr) + "\" })"])
            root.requestVeilSync(true)
          }
        }

        Column {
          anchors.centerIn: parent
          spacing: Style.space(4)
          // Shrink to fit small frozen windows instead of overflowing them.
          scale: Math.min(1, (win.w - 16) / 300, (win.h - 16) / 210)
          transformOrigin: Item.Center
          // Omi doubles as a RESUME button on hover: its eyes morph into the
          // play triangle (animated both ways); clicking thaws straight from
          // the veil.
          Item {
            width: 84
            height: 84
            anchors.horizontalCenter: parent.horizontalCenter
            OmiFace {
              anchors.fill: parent
              cursorX: root.cursorX
              cursorY: root.cursorY
              cursorValid: root.cursorValid
              playMorph: veilPlayArea.containsMouse ? 1 : 0
            }
            MouseArea {
              id: veilPlayArea
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.action("thaw", win)
            }
          }
          // Order: Omi, APP NAME (3x, inverse block), PAUSED.
          Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            width: veilName.implicitWidth + Style.space(20)
            height: veilName.implicitHeight + Style.space(10)
            radius: Style.cornerRadius - 2
            color: "#9ece6a"  // brand green: the veil's opposite
            Text {
              textFormat: Text.PlainText
              id: veilName
              anchors.centerIn: parent
              text: win.app
              color: "#1a1b26"  // theme bg: inverse of the block
              font.family: Style.font.family
              font.pixelSize: Math.round(Style.font.caption * 3)
              font.bold: true
            }
          }
          Text {
            textFormat: Text.PlainText
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.tr("pausedTag")
            color: "#ffffff"
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
          }
        }
      }
    }
  }

  // Event-driven sync: the helper streams Hyprland socket2 events so veils
  // react instantly (focus, workspace and monitor switches, fullscreen,
  // floating, pin, special workspaces, open/close) instead of waiting for
  // the periodic sync. Every event just requests one veil-sync.
  property bool veilEventsDead: false
  Process {
    id: veilEventsProc
    running: root.veilOwner && root.veilsOn && root.engineSettled && root.frozenCount > 0 && !root.veilEventsDead
    command: [root.binPath, "follow"]
    stdout: SplitParser {
      onRead: data => {
        // The engine caps event lines; anything longer is not one of ours.
        if (data.length > 4096) return
        // Focusing or raising an already-fhid=0 window above its veil leaves
        // the z-signature unchanged, so force restacking on Z-order events.
        var forceZ = data.startsWith("activewindowv2>>") || data.startsWith("openwindow>>")
                     || data.startsWith("changefloatingmode>>") || data.startsWith("fullscreen>>")
                     || data.startsWith("pin>>")
        root.requestVeilSync(forceZ)
        // These change veil VISIBILITY (a frozen window leaving/entering a
        // visible workspace, a fullscreen window covering it), not just
        // geometry: rescan so the veil set follows at once.
        if ((data.startsWith("closewindow>>") || data.startsWith("movewindowv2>>")
             || data.startsWith("workspace>>") || data.startsWith("workspacev2>>")
             || data.startsWith("openwindow>>") || data.startsWith("fullscreen>>")
             || data.startsWith("activespecial>>") || data.startsWith("focusedmon>>")
             || data.startsWith("focusedmonv2>>"))
            && !scanProc.running)
          scanProc.running = true
      }
    }
    onExited: {
      root.veilEventsDead = true
      veilEventsRestart.restart()
    }
  }
  Timer {
    id: veilEventsRestart
    interval: 1500
    onTriggered: root.veilEventsDead = false
  }

  // One veil-sync at a time; requests that arrive while one runs coalesce
  // into a single follow-up (keeping --force-z if any asked for it).
  // Cadence: 150ms while a veil is hovered (likely being dragged), 1500ms
  // under critical pressure (spawning costs memory too), else 500ms.
  property int veilHoverCount: 0
  property bool veilSyncPending: false
  property bool veilSyncPendingForce: false
  function requestVeilSync(force) {
    if (!root.veilOwner || !root.veilsOn || !root.engineSettled) return
    if (veilSyncProc.running) {
      root.veilSyncPending = true
      root.veilSyncPendingForce = root.veilSyncPendingForce || force === true
      return
    }
    veilSyncProc.command = root.capped(root.capSmall, 3,
      force === true ? [root.binPath, "veil-sync", "--force-z"] : [root.binPath, "veil-sync"])
    root.veilSyncGen = root.veilSyncGen + 1
    root.veilSyncRunGen = root.veilSyncGen
    veilSyncProc.running = true
  }
  Timer {
    id: veilSyncTimer
    interval: root.veilHoverCount > 0 ? 150 : (root.pressureCritical ? 1500 : 500)
    repeat: true
    running: root.veilOwner && root.veilsOn && root.frozenWinAddrs.length > 0
    onTriggered: root.requestVeilSync(false)
  }
  Process {
    id: veilSyncProc
    command: root.capped(root.capSmall, 3, [root.binPath, "veil-sync"])
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var r = JSON.parse(root.clip(text, root.capSmall) || "{}")
          var pv = r.placed_veils !== null && typeof r.placed_veils === "object" && !Array.isArray(r.placed_veils)
                   ? r.placed_veils : {}
          var placed = {}
          var n = 0
          for (var t in pv) {
            if (n++ >= 256) break
            var addr = root.safeAddr(t)
            var veilAddr = root.safeAddr(pv[t])
            if (addr !== "" && veilAddr !== "") placed[addr] = veilAddr
          }
          if (JSON.stringify(placed) !== JSON.stringify(root.veilPlaced))
            root.veilPlaced = placed
          root.veilPlacedGen = root.veilSyncRunGen
        } catch (e) {}
      }
    }
    onExited: {
      if (!root.veilSyncPending) return
      var force = root.veilSyncPendingForce
      root.veilSyncPending = false
      root.veilSyncPendingForce = false
      Qt.callLater(function() { root.requestVeilSync(force) })
    }
  }


  // Native toplevel: the compositor owns moving/resizing across outputs.
  FloatingWindow {
    id: popupWin
    title: "Task Manager"
    visible: root.popupOpen && root.veilOwner
    implicitWidth: root.cardW
    implicitHeight: root.cardH
    minimumSize: Qt.size(Math.min(440, root.cardW), Math.min(360, root.cardH))
    color: "transparent"
    property bool placing: true
    onVisibleChanged: {
      placing = true
      popupSizeSave.stop()
      if (visible) popupPlaceRetry.restart()
      else popupPlaceRetry.stop()
    }
    // Initial tiled/full-screen geometry is compositor negotiation, not a
    // user resize. Never persist it before the work-area placement completes.
    onWidthChanged: if (visible && !placing && width > 0) { root.cardW = width; popupSizeSave.restart() }
    onHeightChanged: if (visible && !placing && height > 0) { root.cardH = height; popupSizeSave.restart() }
    Timer {
      id: popupSizeSave
      interval: 500
      onTriggered: if (popupWin.visible && !popupWin.placing) {
        root.setPref("cardW", String(root.cardW))
        root.setPref("cardH", String(root.cardH))
      }
    }
    onClosed: root.closePopup()

    Timer {
      id: popupPlaceRetry
      interval: 150
      repeat: true
      property int attempts: 0
      onRunningChanged: if (running) attempts = 0
      onTriggered: {
        if (popupPlaceProc.running) return
        if (++attempts > 20) {
          stop()
          popupWin.placing = false
          console.warn("Task Manager: could not confirm initial window placement")
          return
        }
        popupPlaceProc.running = true
      }
    }
    Process {
      id: popupPlaceProc
      command: root.capped(2048, 6, ["python3", "-I", "-S", root.binDir + "/task-manager-place.py",
                                     String(root.cardW), String(root.cardH)])
      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: {
          try {
            var rect = JSON.parse(root.clip(text, 2048))
            if (rect.w > 0 && rect.w <= 65536 && rect.h > 0 && rect.h <= 65536) {
              root.cardW = rect.w
              root.cardH = rect.h
            }
          } catch (e) {}
        }
      }
      onExited: function(code) {
        if (code === 0 && popupWin.visible) {
          popupPlaceRetry.stop()
          popupWin.placing = false
          popupSizeSave.restart()
        }
      }
    }

    // Feed pointer coordinates to the mascot inside the native window.
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      onPositionChanged: function(mouse) {
        root.cursorX = mouse.x
        root.cursorY = mouse.y
        root.cursorValid = true
      }
    }

    Rectangle {
      id: card
      width: popupWin.width
      height: popupWin.height
      // The compositor moves the toplevel; the card fills its content area.
      color: Color.popups.background
      border.color: Color.popups.border
      border.width: 1
      radius: Style.cornerRadius

      // Keyboard navigation focus target (see root.handleCardKey).
      focus: root.popupOpen
      Keys.onPressed: function(ev) { root.handleCardKey(ev) }
      Keys.onReleased: function(ev) {
        if (root.isSuperKey(ev.key) && root.superHeld) {
          root.superHeld = false
          forceArmTimer.restart()
        }
      }

      // Track pointer movement over the card padding.
      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onPositionChanged: function(mouse) {
          root.cursorX = card.x + mouse.x
          root.cursorY = card.y + mouse.y
          root.cursorValid = true
        }
      }

      ColumnLayout {
        anchors.fill: parent
        anchors.margins: Style.space(12)
        spacing: Style.space(8)

        // Header: brand + drag zone on the left, window actions on the right,
        // and the view switcher centered on the CARD (not on the leftover
        // space). On narrow cards it slides toward the title, then the title
        // collapses to the mascot, then the tabs drop their glyphs.
        Item {
          id: hdr
          Layout.fillWidth: true
          Layout.fillHeight: false
          implicitHeight: Math.max(28, hdrTitle.implicitHeight + Style.space(8))
          z: 5  // button hints overlap the rows below
          readonly property real gap: Style.space(12)
          // Tabs lose their glyphs before anything overlaps.
          readonly property bool veryTight: hdrDrag.width < 340
          // Title + switcher no longer fit side by side: hide the title.
          readonly property bool tight: root.prefsOpen && hdrDrag.width < hdrTitle.implicitWidth
                                                         + hdr.gap + viewSwitch.width + Style.space(8)

          RowLayout {
            anchors.fill: parent
            spacing: Style.space(4)

            // Drag zone (left): grab the header to move the card.
            Item {
              id: hdrDrag
              Layout.fillWidth: true
              Layout.fillHeight: true
              HoverHandler { cursorShape: Qt.SizeAllCursor }
              DragHandler {
                target: null
                onActiveChanged: if (active) popupWin.startSystemMove()
              }
              Row {
                id: hdrBrand
                spacing: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                Text {
                  textFormat: Text.PlainText
                  id: hdrTitle
                  visible: !hdr.tight
                  text: root.tr("title")
                  color: Color.popups.text
                  font.family: Style.font.family
                  font.pixelSize: Style.font.subtitle
                  font.bold: true
                }
              }
            }
            // Group 1: desktop actions (click-kill).
            IconBtn {
              glyph: "\uF05B"
              hint: root.tr("killClickHint")
              onClicked: root.killByClick()
            }
            IconBtn {
              id: shellResetBtn
              visible: false  // macish: solo Omarchy
              glyph: root.forceArmed ? "\uF0E7" : "\uF021"
              danger: root.forceArmed
              hint: root.forceArmed ? root.tr("shellResetForceHint") : root.tr("shellResetHint")
              onClicked: root.shellReset(shellResetBtn.mods)
            }
            Rectangle {
              Layout.preferredWidth: 1
              Layout.preferredHeight: 14
              Layout.leftMargin: 2
              Layout.rightMargin: 2
              color: root.dimText(0.16)
            }
            // Group 2: window & settings (pin, prefs).
            IconBtn {
              glyph: "\uF08D"
              active: root.pinned
              hint: root.tr("pinHint")
              onClicked: root.pinned = !root.pinned
            }
            IconBtn {
              glyph: "\uF013"
              active: root.prefsOpen
              hint: root.tr("prefsBtnHint")
              onClicked: {
                root.prefsOpen = !root.prefsOpen
                if (root.prefsOpen) root.readKeybind()
              }
            }
            Rectangle {
              Layout.preferredWidth: 1
              Layout.preferredHeight: 14
              Layout.leftMargin: 2
              Layout.rightMargin: 2
              color: root.dimText(0.16)
            }
            IconBtn {
              glyph: "\uDB80\uDD56"
              active: false
              hint: root.tr("closeHint")
              onClicked: root.closePopup()
            }
          }

          // View switcher: Processes | GPUs, each with a live badge. While
          // preferences are open it becomes a single "back" crumb, so the
          // panel reads as its own mode rather than as a third tab.
          Rectangle {
            id: viewSwitch
            visible: root.prefsOpen
            readonly property real slotMin: hdrBrand.width + hdr.gap
            readonly property real slotMax: hdrDrag.width - width - Style.space(8)
            // Card-centered while it fits; once the title has collapsed it
            // centers in the free slot between the mascot and the buttons.
            x: Math.round(Math.max(slotMin, Math.min(hdr.width / 2 - width / 2,
                                                     hdr.tight ? (slotMin + slotMax) / 2 : slotMax)))
            anchors.verticalCenter: parent.verticalCenter
            width: prefsCrumb.implicitWidth + 4
            height: 28
            radius: Style.cornerRadius - 1
            color: root.dimText(0.05)
            border.width: 1
            border.color: root.dimText(0.13)


            Rectangle {
              id: prefsCrumb
              visible: root.prefsOpen
              anchors.centerIn: parent
              implicitWidth: crumbRow.implicitWidth + 22
              width: implicitWidth
              height: 24
              radius: Style.cornerRadius - 3
              color: crumbMa.containsMouse ? root.dimText(0.08) : "transparent"
              Row {
                id: crumbRow
                anchors.centerIn: parent
                spacing: 6
                Text {
                  textFormat: Text.PlainText
                  anchors.verticalCenter: parent.verticalCenter
                  text: "\uDB80\uDD41"
                  color: root.dimText(crumbMa.containsMouse ? 0.95 : 0.60)
                  font.family: root.iconFont
                  font.pixelSize: Style.font.body
                }
                Text {
                  textFormat: Text.PlainText
                  anchors.verticalCenter: parent.verticalCenter
                  text: root.tr("prefsTitle")
                  color: Color.accent
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }
              MouseArea {
                id: crumbMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.prefsOpen = false
              }
            }
          }
        }


        // Unified Memory + Live Governor HUD: fixed height (no layout jumps
        // under the cursor on 2s polls), stacked apps | cache | free bar,
        // and one scannable status line with full telemetry on hover.
        ColumnLayout {
          visible: root.activeTab === "processes" || root.prefsOpen
          Layout.fillWidth: true
          Layout.fillHeight: false
          spacing: Style.space(6)
          z: 4
          RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: false
            spacing: Style.space(8)
            Text {
              textFormat: Text.PlainText
              text: "RAM " + root.memUsedPct + "%"
              color: root.usageColor(root.memUsedPct)
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              font.bold: true
            }
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.fmtMem(root.memTotalMb - root.memAvailMb) + " / " + root.fmtMem(root.memTotalMb)
                    + (root.swapUsedMb > 50 ? "  ·  Swap " + root.fmtMem(root.swapUsedMb) : "")
              color: root.dimText(0.72)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
            Pill {
              visible: root.frozenCount > 0
              label: root.frozenCount + " " + root.tr("paused")
            }
            Pill {
              visible: root.engineKind === "python"
              tint: root.dimText(0.7)
              label: root.tr("engineLightTag")
            }
          }

          // Barra della RAM: la parte usata è divisa nelle app che la occupano
          // (icona e nome), poi "Altro", la cache dei file e lo spazio libero.
          Item {
            id: ramBar
            Layout.fillWidth: true
            Layout.preferredHeight: 28
            implicitHeight: 28
            z: 10
            property int hovered: -1
            readonly property real usedFrac: Math.max(0, Math.min(1, root.memUsedPct / 100))
            readonly property real cacheFrac: root.memTotalMb > 0
                                              ? Math.max(0, Math.min(1 - usedFrac, root.memFileCacheMb / root.memTotalMb))
                                              : 0
            Rectangle {
              anchors.fill: parent
              radius: 7
              color: Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.10)
            }
            Rectangle {
              visible: ramBar.cacheFrac > 0.005
              x: ramBar.width * ramBar.usedFrac
              width: ramBar.width * ramBar.cacheFrac
              height: parent.height
              radius: 6
              color: Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.18)
              Text {
                textFormat: Text.PlainText
                anchors.centerIn: parent
                visible: implicitWidth + 8 <= parent.width
                text: root.tr("ramCache")
                color: root.dimText(0.85)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption - 1
                font.bold: true
              }
              HoverHandler { id: cacheHover }
            }
            Item {
              id: ramFreeArea
              x: ramBar.width * (ramBar.usedFrac + ramBar.cacheFrac)
              width: Math.max(0, ramBar.width - x)
              height: parent.height
              Text {
                textFormat: Text.PlainText
                anchors.centerIn: parent
                visible: implicitWidth + 8 <= parent.width
                text: root.tr("ramFreeSeg")
                color: root.dimText(0.55)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption - 1
                font.bold: true
              }
              HoverHandler { id: freeHover }
            }
            Rectangle {
              readonly property bool onCache: cacheHover.hovered
              visible: cacheHover.hovered || freeHover.hovered
              y: ramBar.height + 4
              x: ramBar.width - width
              width: greyTip.implicitWidth + 18
              height: 30
              radius: 8
              color: Color.popups.background
              border.width: 1
              border.color: Color.popups.border
              Text {
                id: greyTip
                textFormat: Text.PlainText
                anchors.centerIn: parent
                text: parent.onCache
                      ? root.trFmt("ramCacheTip", root.fmtMem(root.memFileCacheMb))
                      : root.trFmt("ramFreeTip", root.fmtMem(Math.max(0, root.memAvailMb - root.memFileCacheMb)))
                color: Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }
            Repeater {
              // Il modello è solo il numero: i riquadri restano gli stessi a
              // ogni lettura e le icone non sfarfallano.
              model: root.ramSegments.length
              delegate: Rectangle {
                id: seg
                required property int index
                readonly property var d: root.ramSegments[index] || ({ name: "", cls: "", mb: 0, x: 0, w: 0, other: true })
                x: ramBar.width * d.x
                width: Math.max(0, ramBar.width * d.w - 2)
                height: ramBar.height
                radius: Math.min(6, width / 2)
                clip: true
                color: d.bg ? root.ramBgColors[d.tint % root.ramBgColors.length] : root.usageColor(root.memUsedPct)
                opacity: ramBar.hovered === index ? 1 : (d.other ? 0.5 : (d.bg ? 0.95 : (index % 2 ? 0.78 : 0.94)))
                Behavior on width { NumberAnimation { duration: 250 } }
                Behavior on x { NumberAnimation { duration: 250 } }
                Row {
                  id: segRow
                  anchors.verticalCenter: parent.verticalCenter
                  x: seg.width >= 40 ? 5 : Math.max(0, (seg.width - 16) / 2)
                  spacing: 4
                  AppIcon {
                    visible: !seg.d.other && seg.width >= 16
                    solid: true
                    size: Math.min(18, Math.max(14, seg.width - 4))
                    cls: seg.d.cls
                    name: seg.d.name
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Text {
                    textFormat: Text.PlainText
                    readonly property real room: seg.width - (seg.d.other ? 10 : 31)
                    visible: room >= 24
                    width: Math.min(implicitWidth, room)
                    elide: Text.ElideRight
                    text: seg.d.name
                    color: Color.popups.background
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption - 1
                    font.bold: true
                    anchors.verticalCenter: parent.verticalCenter
                  }
                }
                HoverHandler {
                  onHoveredChanged: {
                    if (hovered) ramBar.hovered = seg.index
                    else if (ramBar.hovered === seg.index) ramBar.hovered = -1
                  }
                }
              }
            }
            Rectangle {
              id: ramTip
              readonly property var d: ramBar.hovered >= 0 ? root.ramSegments[ramBar.hovered] : null
              visible: !!d
              y: ramBar.height + 4
              x: d ? Math.max(0, Math.min(ramBar.width - width, ramBar.width * (d.x + d.w / 2) - width / 2)) : 0
              width: tipRow.implicitWidth + 18
              height: 30
              radius: 8
              color: Color.popups.background
              border.width: 1
              border.color: Color.popups.border
              Row {
                id: tipRow
                anchors.centerIn: parent
                spacing: 6
                AppIcon {
                  visible: !!ramTip.d && !ramTip.d.other
                  size: 18
                  cls: ramTip.d ? ramTip.d.cls : ""
                  name: ramTip.d ? ramTip.d.name : ""
                  anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                  textFormat: Text.PlainText
                  text: ramTip.d ? ramTip.d.name + "  ·  " + root.fmtMem(ramTip.d.mb) + "  ·  "
                                   + Math.round(ramTip.d.mb * 100 / Math.max(1, root.memTotalMb)) + "%" : ""
                  color: Color.popups.text
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  anchors.verticalCenter: parent.verticalCenter
                }
              }
            }
          }

          // Legenda dei processi in background presenti nella barra.
          Flow {
            visible: !root.prefsOpen && root.ramLegend.length > 0
            Layout.fillWidth: true
            spacing: Style.space(10)
            Text {
              textFormat: Text.PlainText
              text: root.tr("background")
              color: root.dimText(0.55)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption - 1
              font.bold: true
            }
            Repeater {
              model: root.ramLegend.length
              delegate: Row {
                required property int index
                readonly property var d: root.ramLegend[index] || ({ name: "", mb: 0, tint: -1, rest: true })
                spacing: 5
                Rectangle {
                  width: 9
                  height: 9
                  radius: 3
                  anchors.verticalCenter: parent.verticalCenter
                  color: parent.d.rest ? root.dimText(0.3) : root.ramBgColors[parent.d.tint % root.ramBgColors.length]
                }
                Text {
                  textFormat: Text.PlainText
                  text: parent.d.name
                  color: Color.popups.text
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption - 1
                }
                Text {
                  textFormat: Text.PlainText
                  text: root.fmtMem(parent.d.mb)
                  color: root.dimText(0.55)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption - 1
                }
              }
            }
          }
        }

        // Engine banner: the full engine was wanted but did not build. The
        // light engine keeps everything working; say so, with the reason.
        Rectangle {
          visible: root.engineState === "failed" && !root.lightChosen && !root.prefsOpen
          Layout.fillWidth: true
          implicitHeight: engineCol.implicitHeight + Style.space(16)
          color: Qt.rgba(Color.warning.r, Color.warning.g, Color.warning.b, 0.12)
          border.color: Qt.rgba(Color.warning.r, Color.warning.g, Color.warning.b, 0.5)
          border.width: 1
          radius: Style.cornerRadius - 2

          Column {
            id: engineCol
            width: parent.width - Style.space(16)
            anchors.centerIn: parent
            spacing: Style.space(4)

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: root.tr("engineFailed")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            Text {
              textFormat: Text.PlainText
              width: parent.width
              visible: root.engineError !== ""
              text: root.engineError
              color: root.dimText(0.6)
              font.family: root.iconFont
              font.pixelSize: Style.font.caption - 1
              wrapMode: Text.WrapAnywhere
              maximumLineCount: 8
              elide: Text.ElideRight
            }
            Button {
              iconText: root.tr("engineRetry")
              bordered: true
              onClicked: root.buildEngine()
            }
          }
        }

        // zswap warning banner: compression off = squeezed RAM goes to disk.
        // Not shown when swap is zram-backed (Omarchy stock): RAM compression
        // already happens there by design.
        Rectangle {
          id: zswapBanner
          visible: !root.zswapEnabled && !root.zramBacked
          Layout.fillWidth: true
          implicitHeight: bannerCol.implicitHeight + Style.space(16)
          color: Qt.rgba(Color.warning.r, Color.warning.g, Color.warning.b, 0.12)
          border.color: Qt.rgba(Color.warning.r, Color.warning.g, Color.warning.b, 0.5)
          border.width: 1
          radius: Style.cornerRadius - 2

          Column {
            id: bannerCol
            width: parent.width - Style.space(16)
            anchors.centerIn: parent
            spacing: Style.space(4)

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: root.zswapAvailable ? root.tr("zswapWarn") : root.tr("zswapNoKernel")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            Text {
              textFormat: Text.PlainText
              width: parent.width
              visible: root.zswapAvailable
              text: root.tr("zswapHow")
              color: Qt.darker(Color.popups.text, 1.5)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption - 1
              wrapMode: Text.WordWrap
            }
          }
        }

        // --- preferences panel (gear): everything configurable lives here --
        // Replaces the process list while open; Esc backs out to the list.
        // Scrollable + clipped so smaller cards never paint prefs over footer.
        Flickable {
          id: prefsFlick
          KineticScroll { target: prefsFlick }
          visible: root.prefsOpen
          Layout.fillWidth: true
          Layout.fillHeight: true
          clip: true
          contentWidth: width
          contentHeight: prefsCol.implicitHeight
          interactive: contentHeight > height
          boundsBehavior: Flickable.StopAtBounds

          Column {
            id: prefsCol
            width: prefsFlick.width - (prefsFlick.contentHeight > prefsFlick.height ? 8 : 0)
            spacing: Style.space(8)

          // Engine choice: light (Python, nothing to build) or full (Rust,
          // built locally when cargo is installed).
          RowLayout {
            width: parent.width
            spacing: Style.space(6)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("engineLabel")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              font.bold: true
            }
            Chip {
              label: root.tr("engineLightName")
              active: !root.engineFull
              onClicked: root.chooseEngine(true)
            }
            Chip {
              label: root.tr("engineFullName")
              active: root.engineFull
              onClicked: root.chooseEngine(false)
            }
          }
          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: root.engineFull ? root.tr("engineFullNote")
                  : root.lightChosen ? root.tr("engineLightNote")
                  : root.engineState === "checking" ? root.tr("engineBuilding")
                  : root.engineState === "nocargo" ? root.tr("engineNoCargo")
                  : root.tr("engineFailed")
            color: Qt.darker(Color.popups.text, 1.4)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption - 1
            wrapMode: Text.WordWrap
          }

          // Optional Hyprland snippets: the plugin never edits the user's
          // config. "Copy" puts the line on the clipboard; the user pastes it
          // into ~/.config/hypr/bindings.lua. Status comes from Hyprland.
          Text {
            textFormat: Text.PlainText
            visible: false  // macish: solo Omarchy
            width: parent.width
            text: root.tr("prefsSnippetHint")
            color: Qt.darker(Color.popups.text, 1.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption - 1
            wrapMode: Text.WordWrap
          }
          RowLayout {
            visible: false  // macish: solo Omarchy
            width: parent.width
            spacing: Style.space(8)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsKeybind")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            Text {
              textFormat: Text.PlainText
              text: "SUPER+SHIFT+T"
              color: root.keybindOn ? Color.accent : Qt.darker(Color.popups.text, 1.5)
              font.family: root.iconFont
              font.pixelSize: Style.font.caption
            }
            Button {
              iconText: root.keybindOn ? root.tr("remove") : root.tr("apply")
              bordered: true
              onClicked: root.configure("show", root.keybindOn ? "remove" : "apply")
            }
          }

          // Emergency shortcut: forced shell reset, handled by Hyprland so it
          // works even when this shell is too frozen to click.
          RowLayout {
            width: parent.width
            spacing: Style.space(8)
            visible: false  // macish: solo Omarchy
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsResetKeybind")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            Text {
              textFormat: Text.PlainText
              text: "SUPER+CTRL+SHIFT+DEL"
              color: root.resetKeybindOn ? "#ff6b60" : Qt.darker(Color.popups.text, 1.5)
              font.family: root.iconFont
              font.pixelSize: Style.font.caption
            }
            Button {
              iconText: root.resetKeybindOn ? root.tr("remove") : root.tr("apply")
              bordered: true
              onClicked: root.configure("reset", root.resetKeybindOn ? "remove" : "apply")
            }
          }

          // Veils over paused windows: need the window rule first.
          RowLayout {
            visible: false  // macish: solo Omarchy
            width: parent.width
            spacing: Style.space(8)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsVeils")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            Button {
              iconText: root.tr("applyRule")
              bordered: true
              onClicked: root.configure("veil", "apply")
            }
            Button {
              iconText: root.veilsOn ? root.tr("prefsOn") : root.tr("prefsOff")
              bordered: true
              onClicked: root.setPref("veils", !root.veilsOn)
            }
          }

          // Watchdog + memory governor (runs inside this shell).
          RowLayout {
            width: parent.width
            spacing: Style.space(8)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsWatchdog")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            Button {
              iconText: root.pref("watchdog", false) ? root.tr("prefsOn") : root.tr("prefsOff")
              bordered: true
              onClicked: root.setPref("watchdog", !root.pref("watchdog", false))
            }
          }

          // Memory governor profile (rootless per-cgroup zram reclaim policy).
          RowLayout {
            width: parent.width
            spacing: Style.space(8)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsGovProfile")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            Button {
              iconText: root.tr("gov_" + root.governorProfile)
              bordered: true
              onClicked: root.cycleGovernorProfile()
            }
          }

          // ANR dialog guard mode (runtime Hyprland IPC, restores original on exit).
          RowLayout {
            width: parent.width
            spacing: Style.space(8)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsAnrMode")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            Button {
              iconText: root.tr("anr_" + root.anrMode)
              bordered: true
              onClicked: root.cycleAnrMode()
            }
          }

          // Bar pill display mode (icon only / numbers / numbers+graph).
          RowLayout {
            visible: false  // macish: il widget non sta nella barra
            width: parent.width
            spacing: Style.space(8)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsBarMode")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
            Button {
              iconText: root.barMode
              bordered: true
              onClicked: root.cycleBarMode()
            }
          }

          // Per-row sparklines.
          RowLayout {
            width: parent.width
            spacing: Style.space(8)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsSpark")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
            Button {
              iconText: root.pref("sparklines", false) ? root.tr("prefsOn") : root.tr("prefsOff")
              bordered: true
              onClicked: root.setPref("sparklines", !root.pref("sparklines", false))
            }
          }

          // Auto-open this card under critical pressure (off by default).
          RowLayout {
            width: parent.width
            spacing: Style.space(8)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsAutoOpen")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
            Button {
              iconText: root.pref("autoOpenOnPressure", false) === true ? root.tr("prefsOn") : root.tr("prefsOff")
              bordered: true
              onClicked: root.setPref("autoOpenOnPressure", root.pref("autoOpenOnPressure", false) !== true)
            }
          }

          // Watchdog: auto-pause the biggest apps when RAM used >= this.
          RowLayout {
            width: parent.width
            spacing: Style.space(8)
            property int v: root.pref("watchMaxRam", root.defaultMaxRam)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsRam")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
            Button {
              iconText: "−"
              bordered: true
              onClicked: if (parent.v > 50) root.setPref("watchMaxRam", parent.v - 1)
            }
            Text {
              textFormat: Text.PlainText
              text: parent.v + "%"
              color: Color.accent
              font.family: root.iconFont
              font.pixelSize: Style.font.caption
            }
            Button {
              iconText: "+"
              bordered: true
              onClicked: if (parent.v < 99) root.setPref("watchMaxRam", parent.v + 1)
            }
          }

          // Watchdog: CPU trigger (Off = disabled; freezes stop CPU burn).
          RowLayout {
            width: parent.width
            spacing: Style.space(8)
            property int v: root.pref("watchMaxCpu", 0)
            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: root.tr("prefsCpu")
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
            Button {
              iconText: "−"
              bordered: true
              onClicked: if (parent.v > 0) root.setPref("watchMaxCpu", parent.v <= 55 ? 0 : parent.v - 5)
            }
            Text {
              textFormat: Text.PlainText
              text: parent.v === 0 ? root.tr("prefsOff") : parent.v + "%"
              color: Color.accent
              font.family: root.iconFont
              font.pixelSize: Style.font.caption
            }
            Button {
              iconText: "+"
              bordered: true
              onClicked: if (parent.v < 99) root.setPref("watchMaxCpu", parent.v === 0 ? 50 : parent.v + 5)
            }
          }

          RowLayout {
            width: parent.width
            spacing: Style.space(8)
            Button {
              iconText: root.tr("prefsRefresh")
              bordered: true
              onClicked: root.refresh()
            }
            Item { Layout.fillWidth: true; height: 1 }
          }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: root.tr("prefsHint")
              color: root.dimText(0.55)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption - 1
              wrapMode: Text.WrapAnywhere
            }
          }
          Rectangle {
            visible: prefsFlick.contentHeight > prefsFlick.height
            anchors.right: parent.right
            width: 3
            radius: 1.5
            y: prefsFlick.visibleArea.yPosition * prefsFlick.height
            height: Math.max(24, prefsFlick.visibleArea.heightRatio * prefsFlick.height)
            color: root.dimText(0.28)
          }
        }




        // Search + segmented quick filters, then the column titles.
        RowLayout {
          visible: !root.prefsOpen && root.activeTab === "processes"
          Layout.fillWidth: true
          Layout.fillHeight: false
          spacing: Style.space(6)
          TextField {
            id: searchField
            // Native editable TextInput can import an unbounded foreign
            // clipboard on selection changes. Keep it permanently read-only;
            // typed edits and explicit paste use a bounded path instead.
            readOnly: true
            maximumLength: 256
            function insertSafe(value) {
              var edit = UiSafety.edit(text, selectionStart, selectionEnd, value)
              text = edit.text
              cursorPosition = edit.cursor
              deselect()
            }
            Keys.onPressed: function(event) {
              var control = (event.modifiers & (Qt.ControlModifier | Qt.MetaModifier)) !== 0
              if ((control && event.key === Qt.Key_V)
                  || ((event.modifiers & Qt.ShiftModifier) && event.key === Qt.Key_Insert)) {
                if (!searchPasteProc.running) searchPasteProc.running = true
                event.accepted = true
              } else if (control && event.key === Qt.Key_A) {
                selectAll()
                event.accepted = true
              } else if (!control && (event.key === Qt.Key_Backspace || event.key === Qt.Key_Delete)) {
                var a = selectionStart, b = selectionEnd
                if (a === b) {
                  if (event.key === Qt.Key_Backspace) a = Math.max(0, cursorPosition - 1)
                  else b = Math.min(text.length, cursorPosition + 1)
                }
                var edit = UiSafety.edit(text, a, b, "")
                text = edit.text; cursorPosition = edit.cursor; deselect()
                event.accepted = true
              } else if (!control && !(event.modifiers & Qt.AltModifier)
                         && event.text && event.text.charCodeAt(0) >= 32) {
                insertSafe(event.text)
                event.accepted = true
              }
            }
            Layout.fillWidth: true
            Layout.preferredHeight: 26
            verticalPadding: 2
            font.pixelSize: Style.font.caption
            foreground: Color.popups.text
            placeholderText: root.tr("searchHint")
            onTextChanged: root.filterText = text
            Keys.onEscapePressed: { text = ""; card.forceActiveFocus() }
            Keys.onReturnPressed: card.forceActiveFocus()
          }
          // Segmented filter bar: reads as a view selector, not status pills.
          Rectangle {
            implicitWidth: segRow.implicitWidth + 4
            implicitHeight: 26
            radius: 6
            color: Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.05)
            border.color: Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.14)
            border.width: 1
            Row {
              id: segRow
              anchors.centerIn: parent
              spacing: 2
              Repeater {
                model: [["all", root.tr("fAll")], ["paused", root.tr("fPaused")],
                        ["cpu", "CPU ≥5%"], ["ram", "RAM ≥500M"]]
                Rectangle {
                  required property var modelData
                  readonly property bool on: root.quickFilter === modelData[0]
                  implicitWidth: segLbl.implicitWidth + 12
                  implicitHeight: 22
                  radius: 4
                  color: on ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.20)
                            : segMa.containsMouse ? Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.08)
                                                  : "transparent"
                  Text {
                    id: segLbl
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    text: parent.modelData[1]
                    color: parent.on ? Color.accent : root.dimText(0.75)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption - 1
                    font.bold: parent.on
                  }
                  MouseArea {
                    id: segMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.quickFilter = parent.modelData[0]
                  }
                }
              }
            }
          }
        }
        RowLayout {
          visible: !root.prefsOpen && root.activeTab === "processes"
          Layout.fillWidth: true
          Layout.fillHeight: false
          Layout.leftMargin: Style.space(8)
          Layout.rightMargin: Style.space(8)
          spacing: Style.space(8)
          Item { Layout.preferredWidth: 14 + 20 + Style.space(8); height: 1 }
          ColHead { key: "name"; alignEnd: false; Layout.fillWidth: true }
          Item { visible: root.pref("sparklines", false); Layout.preferredWidth: 50; height: 1 }
          ColHead { key: "cpu"; cellWidth: root.cpuColW }
          ColHead { key: "ram"; cellWidth: root.ramColW }
          Item { Layout.preferredWidth: 44 + Style.space(8); height: 1 }
        }

        // The list FLEXES: it absorbs leftover card space, so the Activity
        // section and footer pin to the bottom with no dead space.
        // A ListView (not Flickable+Repeater): delegates update IN PLACE
        // from the reconciled ListModel — no destroy/recreate flicker on
        // each 2s poll — and it scrolls natively.
        ListView {
          id: listFlick
          KineticScroll { id: listKinetic; target: listFlick }
          // tutte le righe pronte in anticipo: nessuna viene creata mentre si scorre
          cacheBuffer: 4000
          visible: !root.prefsOpen && root.activeTab === "processes"
          Layout.fillWidth: true
          Layout.fillHeight: true
          Layout.minimumHeight: 110
          clip: true
          spacing: Style.space(5)
          model: appsModel

          // Subtle scroll indicator on the right edge when content overflows.
          Rectangle {
            visible: listFlick.contentHeight > listFlick.height
            z: 5
            anchors.right: parent.right
            width: 3
            radius: 1.5
            y: listFlick.visibleArea.yPosition * listFlick.height
            height: Math.max(24, listFlick.visibleArea.heightRatio * listFlick.height)
            color: root.dimText(0.28)
          }

          header: Text {
            textFormat: Text.PlainText
            width: listFlick.width
            // An invisible header still takes its height in a ListView.
            height: visible ? implicitHeight + Style.space(6) : 0
            visible: root.apps.length === 0 && root.engineReady
            text: root.filterText !== "" || root.quickFilter !== "all" ? root.tr("noMatch") : root.tr("noApps")
            color: Qt.darker(Color.popups.text, 1.4)
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          delegate: Column {
            required property int index
            // Quickshell's ListView does not inject ListModel roles into
            // delegate context (neither bare names nor a per-item `model`
            // object). Bind content to the reconciled data array instead —
            // reconcileApps() keeps model order == root.apps order, and the
            // binding re-evaluates on every poll without recreating rows.
            property var app: (index >= 0 && index < root.apps.length && root.apps[index]) ? root.apps[index] : ({})
            width: listFlick.width
            spacing: 0

                Rectangle {
                  id: appCard
                  width: parent.width
                  height: row.implicitHeight + Style.space(12)
                  HoverHandler { id: appRowHover }
                  // Keyboard selection highlight (only when the keyboard owns
                  // the popup — pinned cards take no keys).
                  color: (index === root.selIdx && !root.pinned)
                         ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.18)
                         : app.frozen
                           ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.08)
                           : appRowHover.hovered
                             ? Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.07)
                             : Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.03)
                  radius: Style.cornerRadius - 2

                  RowLayout {
                    id: row
                    width: parent.width - Style.space(16)
                    anchors.centerIn: parent
                    spacing: Style.space(8)

                    // Tree expander slot: FIXED WIDTH even when the app has
                    // no subprocesses, so every name starts at the same x.
                    Item {
                      width: 14
                      height: 14
                      Layout.alignment: Qt.AlignVCenter
                      Text {
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        visible: app.procs > 1
                        text: root.expandedProcs[app.pid] ? "\uDB80\uDD40" : "\uDB80\uDD42"
                        color: Qt.darker(Color.popups.text, 1.5)
                        font.family: root.iconFont
                        font.pixelSize: Style.font.caption
                      }
                      MouseArea {
                        anchors.fill: parent
                        enabled: app.procs > 1
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.toggleExpand(app.pid)
                      }
                    }

                    AppIcon {
                      cls: app["class"] || ""
                      name: app.name || ""
                      dim: !!app.frozen
                    }

                    // Click the app name/title to focus its window.
                    MouseArea {
                      Layout.fillWidth: true
                      Layout.preferredHeight: nameCol.implicitHeight
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.action("focus", app)

                      Column {
                        id: nameCol
                        width: parent.width
                        spacing: Style.space(2)

                        RowLayout {
                          width: parent.width
                          spacing: Style.space(5)
                          readonly property var limInfo: app.unit ? root.govLimitedByUnit[app.unit] : null
                          readonly property var napInfo: app.unit ? root.govNappedByUnit[app.unit] : null
                          Text {
                            textFormat: Text.PlainText
                            Layout.fillWidth: true
                            Layout.maximumWidth: Math.ceil(implicitWidth)
                            text: app.name || ""
                            color: app.frozen ? root.dimText(0.50) : Color.popups.text
                            font.family: Style.font.family
                            font.pixelSize: Style.font.body
                            font.bold: true
                            elide: Text.ElideRight
                          }
                          Pill {
                            id: pausedPill
                            visible: !!app.frozen
                            label: root.tr("pausedTag")
                          }
                          Pill {
                            visible: !app.frozen && !!parent.limInfo
                            tint: Color.warning
                            label: parent.limInfo ? ("≤" + root.fmtMem(parent.limInfo.high_mb || 0)) : ""
                          }
                          Pill {
                            visible: !app.frozen && !!parent.napInfo
                            tint: Color.accent
                            label: (parent.napInfo && parent.napInfo.uclamp !== null && parent.napInfo.uclamp !== undefined)
                                   ? root.tr("tagEco") : root.tr("tagNap")
                          }
                          Item { Layout.fillWidth: true; height: 1 }
                        }
                        Text {
                          textFormat: Text.PlainText
                          width: parent.width
                          text: (app.title || "")
                                + (app.windows > 1 ? "  ·  " + app.windows + " " + root.tr("windows") : "")
                                + (app.procs > 1 ? "  ·  " + app.procs + " " + root.tr("procs") : "")
                                + ((app.gpu_mb || 0) >= 16 ? "  ·  GPU " + root.fmtMem(app.gpu_mb) : "")
                          color: root.dimText(0.58)
                          font.family: Style.font.family
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                        }
                      }
                    }

                    // Per-row sparkline (RSS history from the watchdog).
                    // Canvas: one atomic repaint per update — a Repeater of
                    // per-bar delegates flickers as they are recreated.
                    Canvas {
                      id: sparkCanvas
                      width: 50
                      height: 14
                      visible: root.pref("sparklines", false)
                      Layout.alignment: Qt.AlignVCenter
                      property var sd: root.sparkFor(app.unit, app.pid, 24)
                      onSdChanged: requestPaint()
                      onPaint: {
                        var ctx = getContext("2d")
                        ctx.reset()
                        if (!sd || sd.length === 0) return
                        var bw = width / sd.length
                        for (var i = 0; i < sd.length; i++) {
                          ctx.fillStyle = root.sparkColor(sd[i], app.frozen)
                          var bh = Math.max(1, sd[i] * height)
                          ctx.fillRect(i * bw, height - bh, Math.max(1, bw - 1), bh)
                        }
                      }
                    }

                    ValueCell {
                      cellWidth: root.cpuColW
                      property real v: root.cpuVal(app.unit, app.pid)
                      text: root.cpuFor(app.unit, app.pid) || "—"
                      color: app.frozen ? root.dimText(0.45) : root.cpuColor(v)
                    }
                    ValueCell {
                      cellWidth: root.ramColW
                      property int totalMb: (app.rss_mb || 0) + (app.gpu_mb || 0)
                      text: root.fmtMem(totalMb)
                      color: app.frozen ? root.dimText(0.45) : root.memColor(totalMb)
                      font.pixelSize: Style.font.body
                      font.bold: true
                    }
                    RowBtn {
                      glyph: app.frozen ? "\uDB81\uDC0A" : "\uDB80\uDFE4"
                      accent: !!app.frozen
                      onClicked: root.action(app.frozen ? "thaw" : "freeze", app)
                    }
                    RowBtn {
                      glyph: "\uDB80\uDD56"
                      danger: true
                      onClicked: root.action("kill", app)
                    }
                  }
                }

                // Window titles of the expanded app (one row per window).
                Repeater {
                  model: root.expandedProcs[app.pid]
                         ? (app.wins || []).filter(function(w) { return w.title && w.title !== "" }).slice(0, 64)
                         : []
                  Rectangle {
                    id: winRow
                    required property var modelData
                    width: parent ? parent.width - Style.space(32) : 0
                    x: Style.space(32)
                    height: Math.max(winText.implicitHeight, 16) + Style.space(2)
                    color: "transparent"
                    Text {
                      textFormat: Text.PlainText
                      id: winText
                      width: parent.width
                      text: "▸ " + ((winRow.modelData && winRow.modelData.title) || "")
                      color: root.dimText(0.75)
                      font.family: Style.font.family
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }
                  }
                }

                // Expanded subprocess rows (tree view). Aligned with parent's
                // right inset and RAM column.
                Repeater {
                  model: root.subRows(app.pid)
                  Rectangle {
                    required property var modelData
                    property var proc: modelData || ({})
                    width: parent ? parent.width : 0
                    height: subRow.implicitHeight + Style.space(4)
                    color: proc.state === "T"
                           ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.08)
                           : "transparent"
                    radius: Style.cornerRadius - 2

                    RowLayout {
                      id: subRow
                      width: parent.width - Style.space(16)
                      anchors.centerIn: parent
                      spacing: Style.space(8)

                      Item { Layout.preferredWidth: Style.space(18); height: 1 }
                      Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        // Role beats comm: chromium/electron children all
                        // share the parent's comm, the role is the real info
                        // ("renderer" = a tab, "gpu", "network", ...).
                        text: "└ " + (proc.role && proc.role !== "" ? proc.role : proc.comm)
                        color: root.dimText(0.72)
                        font.family: root.iconFont
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                      }
                      Text {
                        textFormat: Text.PlainText
                        text: proc.state
                        color: proc.state === "T" ? Color.accent
                               : (proc.state === "Z" ? Color.urgent
                               : (proc.state === "R" ? Color.warning
                               : root.dimText(0.45)))
                        font.family: root.iconFont
                        font.pixelSize: Style.font.caption
                        font.bold: proc.state === "T" || proc.state === "Z" || proc.state === "R"
                      }
                      ValueCell {
                        cellWidth: root.ramColW
                        text: root.fmtMem(proc.rss_mb || 0)
                        color: root.dimText(0.60)
                      }
                      // Single-thread control: signals on this pid only —
                      // the scope freezer would pause the WHOLE family.
                      RowBtn {
                        glyph: proc.state === "T" ? "\uDB81\uDC0A" : "\uDB80\uDFE4"
                        accent: proc.state === "T"
                        onClicked: root.action(proc.state === "T" ? "thaw-pid" : "freeze-pid", proc)
                      }
                      RowBtn {
                        glyph: "\uDB80\uDD56"
                        danger: true
                        onClicked: root.action("kill-pid", proc)
                      }
                    }
                  }
                }
              }
          footer: Column {
            width: listFlick.width
            spacing: Style.space(5)

            // --- background processes (no window), grouped by comm ---
            Item {
              visible: root.background.length > 0
              width: parent.width
              height: visible ? bgHdr.implicitHeight + Style.space(12) : 0
              Rectangle {
                anchors.top: parent.top
                anchors.topMargin: Style.space(6)
                width: parent.width
                height: 1
                color: root.dimText(0.10)
              }
              Text {
                id: bgHdr
                textFormat: Text.PlainText
                anchors.bottom: parent.bottom
                text: root.tr("background") + "  ·  " + root.background.length
                color: root.dimText(0.55)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
              }
            }

            Repeater {
              id: bgRep
              model: root.background.length
              Rectangle {
                                required property int index
                property var bg: root.background[index] || ({ name: "", procs: 0, rss_mb: 0, pid: 0 })
                width: listFlick.width
                height: bgRow.implicitHeight + Style.space(8)
                HoverHandler { id: bgRowHover }
                color: ((root.apps.length + index) === root.selIdx && !root.pinned)
                       ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.18)
                       : bg.frozen
                         ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.08)
                         : bgRowHover.hovered
                           ? Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.05)
                           : "transparent"
                radius: Style.cornerRadius - 2

                RowLayout {
                  id: bgRow
                  width: parent.width - Style.space(16)
                  anchors.centerIn: parent
                  spacing: Style.space(8)

                  // Fixed slot matching the windowed rows' expander column.
                  Item { width: 14; height: 1 }
                  AppIcon {
                    name: bg.name || ""
                    dim: !!bg.frozen
                  }
                  Column {
                    id: bgNameCol
                    Layout.fillWidth: true
                    spacing: 0
                    RowLayout {
                      width: parent.width
                      spacing: Style.space(5)
                      readonly property var limInfo: bg.unit ? root.govLimitedByUnit[bg.unit] : null
                      readonly property var napInfo: bg.unit ? root.govNappedByUnit[bg.unit] : null
                      Text {
                        textFormat: Text.PlainText
                        Layout.fillWidth: true
                        Layout.maximumWidth: Math.ceil(implicitWidth)
                        text: bg.name || ""
                        color: bg.frozen ? root.dimText(0.45) : Color.popups.text
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        font.bold: true
                        elide: Text.ElideRight
                      }
                      Pill {
                        id: bgPill
                        visible: !!bg.frozen
                        label: root.tr("pausedTag")
                      }
                      Pill {
                        visible: !bg.frozen && !!parent.limInfo
                        tint: Color.warning
                        label: parent.limInfo ? ("≤" + root.fmtMem(parent.limInfo.high_mb || 0)) : ""
                      }
                      Pill {
                        visible: !bg.frozen && !!parent.napInfo
                        tint: Color.accent
                        label: (parent.napInfo && parent.napInfo.uclamp !== null && parent.napInfo.uclamp !== undefined)
                               ? root.tr("tagEco") : root.tr("tagNap")
                      }
                      Item { Layout.fillWidth: true; height: 1 }
                    }
                    Text {
                      textFormat: Text.PlainText
                      width: parent.width
                      visible: text !== ""
                      text: (bg.procs > 1 ? bg.procs + " " + root.tr("procs") : "")
                            + (bg.procs > 1 && bg.swap_mb > 0 ? "  ·  " : "")
                            + (bg.swap_mb > 0 ? "swap " + root.fmtMem(bg.swap_mb) : "")
                      color: root.dimText(0.55)
                      font.family: Style.font.family
                      font.pixelSize: Style.font.caption - 1
                      elide: Text.ElideRight
                    }
                  }
                  // Same sparkline as the windowed rows.
                  Canvas {
                    width: 50
                    height: 14
                    visible: root.pref("sparklines", false)
                    Layout.alignment: Qt.AlignVCenter
                    property var sd: root.sparkFor(bg.hkey, bg.pid, 24)
                    onSdChanged: requestPaint()
                    onPaint: {
                      var ctx = getContext("2d")
                      ctx.reset()
                      if (!sd || sd.length === 0) return
                      var bw = width / sd.length
                      for (var i = 0; i < sd.length; i++) {
                        ctx.fillStyle = root.sparkColor(sd[i], bg.frozen)
                        var bh = Math.max(1, sd[i] * height)
                        ctx.fillRect(i * bw, height - bh, Math.max(1, bw - 1), bh)
                      }
                    }
                  }
                  ValueCell {
                    cellWidth: root.cpuColW
                    property real v: root.cpuVal(bg.hkey, bg.pid)
                    text: root.cpuFor(bg.hkey, bg.pid) || "—"
                    color: bg.frozen ? root.dimText(0.45) : root.cpuColor(v)
                  }
                  ValueCell {
                    cellWidth: root.ramColW
                    text: root.fmtMem(bg.rss_mb || 0)
                    color: bg.frozen ? root.dimText(0.45) : root.memColor(bg.rss_mb || 0)
                    font.bold: true
                  }
                  // Pause (scope or signal fallback) + kill, on every row.
                  RowBtn {
                    glyph: bg.frozen ? "\uDB81\uDC0A" : "\uDB80\uDFE4"
                    accent: bg.frozen
                    onClicked: root.action(bg.frozen ? "thaw" : "freeze", bg)
                  }
                  RowBtn {
                    glyph: "\uDB80\uDD56"
                    danger: true
                    onClicked: root.action("kill", bg)
                  }
                }
              }
            }

            // --- system daemons (not ours): what eats resources when the
            // machine feels slow. Informational only — we cannot signal
            // foreign pids, so these rows carry no buttons. ---
            Item {
              visible: root.system.length > 0
              width: parent.width
              height: visible ? sysHdr.implicitHeight + Style.space(12) : 0
              Rectangle {
                anchors.top: parent.top
                anchors.topMargin: Style.space(6)
                width: parent.width
                height: 1
                color: root.dimText(0.10)
              }
              Text {
                id: sysHdr
                textFormat: Text.PlainText
                anchors.bottom: parent.bottom
                text: root.tr("system") + "  ·  " + root.system.length
                color: root.dimText(0.55)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
              }
            }

            Repeater {
              id: sysRep
              model: root.system.length
              Rectangle {
                                required property int index
                property var sys: root.system[index] || ({ name: "", procs: 0, rss_mb: 0, pid: 0 })
                width: listFlick.width
                height: sysRow.implicitHeight + Style.space(8)
                color: "transparent"
                radius: Style.cornerRadius - 2

                RowLayout {
                  id: sysRow
                  width: parent.width - Style.space(16)
                  anchors.centerIn: parent
                  spacing: Style.space(8)

                  Item { width: 14; height: 1 }
                  AppIcon {
                    name: sys.name || ""
                    dim: true
                  }
                  Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: (sys.name || "") + (sys.procs > 1 ? "  ·  " + sys.procs + " " + root.tr("procs") : "")
                    color: Qt.darker(Color.popups.text, 1.6)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                  // Muted sparkline + CPU%: informational, like the row.
                  Canvas {
                    width: 50
                    height: 14
                    visible: root.pref("sparklines", false)
                    Layout.alignment: Qt.AlignVCenter
                    property var sd: root.sparkFor(sys.hkey, sys.pid, 24)
                    onSdChanged: requestPaint()
                    onPaint: {
                      var ctx = getContext("2d")
                      ctx.reset()
                      if (!sd || sd.length === 0) return
                      var bw = width / sd.length
                      for (var i = 0; i < sd.length; i++) {
                        ctx.fillStyle = root.sparkColor(sd[i], true)
                        var bh = Math.max(1, sd[i] * height)
                        ctx.fillRect(i * bw, height - bh, Math.max(1, bw - 1), bh)
                      }
                    }
                  }
                  ValueCell {
                    cellWidth: root.cpuColW
                    text: root.cpuFor(sys.hkey, sys.pid) || "—"
                    color: Qt.darker(Color.popups.text, 1.6)
                  }
                  ValueCell {
                    cellWidth: root.ramColW
                    text: root.fmtMem(sys.rss_mb || 0)
                    color: Qt.darker(Color.popups.text, 1.6)
                  }
                  // Same width as the action buttons of the rows above.
                  Item { Layout.preferredWidth: 44 + Style.space(8); height: 1 }
                }
              }
            }
          }
        }

        // Gestione automatica della memoria (il "governor"), sotto l'elenco:
        // titolo con lo stato, sotto il dettaglio; al passaggio i dati tecnici.
        Rectangle {
          id: govHud
          visible: !root.prefsOpen && root.activeTab === "processes" && root.memTotalMb > 0
          Layout.fillWidth: true
          Layout.fillHeight: false
          implicitHeight: govCol.implicitHeight + Style.space(14)
          readonly property bool off: !root.govEnabled || root.governorProfile === "off"
          readonly property bool acting: root.govLimited.length > 0 || root.govNapped.length > 0
                                         || root.govFilecacheGuard || root.govCpuBusy
                                         || root.governorLevel !== "calm"
          radius: Style.cornerRadius - 2
          color: acting ? Qt.rgba(root.govTint.r, root.govTint.g, root.govTint.b, 0.10)
                        : Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.04)
          border.color: acting ? Qt.rgba(root.govTint.r, root.govTint.g, root.govTint.b, 0.32) : "transparent"
          border.width: 1

          Column {
            id: govCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(10)
            spacing: Style.space(3)

            RowLayout {
              width: parent.width
              spacing: Style.space(6)
              Rectangle {
                Layout.preferredWidth: 7
                Layout.preferredHeight: 7
                radius: 3.5
                color: root.govTint
              }
              Text {
                textFormat: Text.PlainText
                Layout.fillWidth: true
                text: root.tr("govTitle")
                color: Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
                elide: Text.ElideRight
              }
              Text {
                textFormat: Text.PlainText
                text: govHud.off ? root.tr("govLevel_off")
                                 : root.tr("govLevel_" + root.governorLevel) + " · " + root.tr("gov_" + root.governorProfile)
                color: root.govTint
                font.family: Style.font.family
                font.pixelSize: Style.font.caption - 1
                font.bold: true
              }
            }
            Text {
              textFormat: Text.PlainText
              width: parent.width
              visible: text !== ""
              text: root.govStatusSummary()
              color: root.dimText(govHud.acting ? 0.88 : 0.65)
              font.family: Style.font.family
              font.pixelSize: Style.font.caption - 1
              wrapMode: Text.WordWrap
              maximumLineCount: 2
              elide: Text.ElideRight
            }
          }
          MouseArea {
            id: govHudMa
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.NoButton
          }
          Rectangle {
            visible: govHudMa.containsMouse
            anchors.left: parent.left
            anchors.bottom: parent.top
            anchors.bottomMargin: 4
            z: 20
            width: Math.min(govTip.implicitWidth, govHud.width) + 14
            height: govTip.implicitHeight + 10
            radius: 5
            color: Color.popups.background
            border.color: Color.popups.border
            border.width: 1
            Text {
              id: govTip
              textFormat: Text.PlainText
              anchors.centerIn: parent
              width: Math.min(implicitWidth, govHud.width - 14)
              text: root.govHoverDetail()
              color: Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption - 1
              wrapMode: Text.WordWrap
            }
          }
        }

        // App ferme nello swap: sotto la gestione memoria, con il pulsante per
        // chiuderle. La x nasconde l'avviso per un giorno, senza toccare l'app.
        Repeater {
          model: root.prefsOpen ? [] : root.suggestions.filter(function(sg) {
            return sg.kind === "sleeper" && sg.action === "kill" && !root.sugHidden(sg.name)
          }).slice(0, 2)
          Rectangle {
            id: sugCard
            required property var modelData
            Layout.fillWidth: true
            Layout.fillHeight: false
            implicitHeight: sugRow.implicitHeight + Style.space(16)
            radius: Style.cornerRadius - 2
            color: Qt.rgba(Color.popups.text.r, Color.popups.text.g, Color.popups.text.b, 0.04)

            RowLayout {
              id: sugRow
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(10)
              anchors.rightMargin: Style.space(8)
              spacing: Style.space(10)

              AppIcon { name: sugCard.modelData.name; size: 22 }
              Column {
                Layout.fillWidth: true
                spacing: Style.space(1)
                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  text: root.trFmt("sugSleeperTitle", sugCard.modelData.name, root.fmtMem(sugCard.modelData.swap_mb))
                  color: Color.popups.text
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  elide: Text.ElideRight
                }
                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  text: root.tr("sugSleeperHint")
                  color: root.dimText(0.65)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption - 1
                  elide: Text.ElideRight
                }
              }
              Rectangle {
                Layout.preferredWidth: Math.min(closeLabel.implicitWidth + 24, 210)
                Layout.preferredHeight: 28
                radius: 14
                color: Color.on
                opacity: closeMa.containsMouse ? 0.85 : 1
                Text {
                  id: closeLabel
                  textFormat: Text.PlainText
                  anchors.centerIn: parent
                  width: Math.min(implicitWidth, parent.width - 16)
                  text: root.trFmt("sugClose", sugCard.modelData.name)
                  color: Color.onText
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption - 1
                  font.bold: true
                  elide: Text.ElideRight
                }
                MouseArea {
                  id: closeMa
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.action("kill", sugCard.modelData)
                }
              }
              RowBtn {
                glyph: "\uDB80\uDD56"
                onClicked: root.hideSug(sugCard.modelData.name)
              }
            }
          }
        }


        Row {
          visible: root.frozenCount > 0
          Layout.alignment: Qt.AlignHCenter
          spacing: Style.space(8)
          Button {
            iconText: "▶▶  " + root.tr("resumeAll")
            bordered: true
            onClicked: root.resumeAll()
          }
          // Continuar: keep them paused, dismiss the dialog (reopens in 60s
          // if pressure is still critical and nothing was closed).
          Button {
            iconText: root.tr("continueBtn")
            bordered: true
            onClicked: root.closePopup()
          }
        }

      }

    }
  }

  // --- bar pill ---
  Item {
    anchors.fill: parent

    // Centered inside the FIXED-width slot: the slot never resizes, so the
    // cluster is stable across modes and never pushes bar neighbors.
    // (anchors.right broke rendering: the bar slot sizes from implicitWidth
    // and the row collapsed off-slot.)
    Row {
      anchors.centerIn: parent
      spacing: 4
      Text {
        textFormat: Text.PlainText
        text: "\uF0AE"
        color: root.usageColor(Math.max(root.cpuNow, root.memNow))
        font.family: root.faFont
        font.pixelSize: Style.font.body
        anchors.verticalCenter: parent.verticalCenter
      }
      // CPU: microchip + fixed-width % + its OWN sparkline (graph mode).
      Text {
        textFormat: Text.PlainText
        visible: root.barMode !== "off"
        text: "\uF2DB " + ("   " + root.cpuNow.toFixed(0)).slice(-3) + "%"
        color: root.usageColor(root.cpuNow)
        font.family: root.faFont
        font.pixelSize: Style.font.caption
        anchors.verticalCenter: parent.verticalCenter
      }
      Canvas {
        visible: root.barMode === "graph"
        width: 30
        height: 12
        anchors.verticalCenter: parent.verticalCenter
        property var series: (root.hist && root.hist.cpu) ? root.hist.cpu : []
        onSeriesChanged: requestPaint()
        onPaint: {
          var ctx = getContext("2d")
          ctx.reset()
          var n = series.length
          if (n < 2) return
          var start = Math.max(0, n - 12)
          var count = n - start
          var max = 20
          for (var s = start; s < n; s++) if (series[s] > max) max = series[s]
          max *= 1.15
          var step = width / 11
          ctx.strokeStyle = root.usageColor(root.cpuNow)
          ctx.lineWidth = 1.5
          ctx.beginPath()
          for (var i = 0; i < count; i++) {
            var v = Math.min(max, series[start + i]) / max
            var y = height - 1 - v * (height - 2)
            if (i === 0) ctx.moveTo(1, y)
            else ctx.lineTo(1 + i * step, y)
          }
          ctx.stroke()
        }
      }
      // RAM: cubes (blocks) + fixed-width % + its OWN sparkline (graph mode).
      Text {
        textFormat: Text.PlainText
        visible: root.barMode !== "off"
        text: "\uF1B3 " + ("   " + root.memNow.toFixed(0)).slice(-3) + "%"
        color: root.usageColor(root.memNow)
        font.family: root.faFont
        font.pixelSize: Style.font.caption
        anchors.verticalCenter: parent.verticalCenter
      }
      Canvas {
        visible: root.barMode === "graph"
        width: 30
        height: 12
        anchors.verticalCenter: parent.verticalCenter
        property var series: (root.hist && root.hist.mem) ? root.hist.mem : []
        onSeriesChanged: requestPaint()
        onPaint: {
          var ctx = getContext("2d")
          ctx.reset()
          var n = series.length
          if (n < 2) return
          var start = Math.max(0, n - 12)
          var count = n - start
          var max = 20
          for (var s = start; s < n; s++) if (series[s] > max) max = series[s]
          max *= 1.15
          var step = width / 11
          ctx.strokeStyle = root.usageColor(root.memNow)
          ctx.lineWidth = 1.5
          ctx.beginPath()
          for (var i = 0; i < count; i++) {
            var v = Math.min(max, series[start + i]) / max
            var y = height - 1 - v * (height - 2)
            if (i === 0) ctx.moveTo(1, y)
            else ctx.lineTo(1 + i * step, y)
          }
          ctx.stroke()
        }
      }
    }

    Rectangle {
      visible: root.frozenCount > 0
      anchors.right: parent.right
      anchors.top: parent.top
      width: 14; height: 14; radius: 7
      color: "#ff3b30"
      Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: root.frozenCount > 9 ? "9+" : String(root.frozenCount)
        color: "#ffffff"
        font.family: Style.font.family
        font.pixelSize: 8
        font.bold: true
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    onClicked: function(mouse) {
      if (mouse.button === Qt.LeftButton) {
        root.writePopupState(!root.popupOpen)
        if (!root.popupOpen) root.refresh()
      }
    }
  }

  Component.onCompleted: {
    root.veilOwner = Shared.register(root)
    Quickshell.execDetached([root.lightPath, "popup", "0"])
    root.refresh()
  }
}
