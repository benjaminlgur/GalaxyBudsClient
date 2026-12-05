import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import Quickshell.Bluetooth
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Galaxy Buds controls for the Omarchy bar. The icon appears only while a pair
// registered in GalaxyBudsClient is connected over Bluetooth; the panel reads
// and drives the buds through GalaxyBudsClient's D-Bus interface, since only
// one program can hold the earbuds' serial channel at a time.
Panel {
  id: root
  moduleName: "benjaminlgur.galaxybuds"
  ipcTarget: "benjaminlgur.galaxybuds"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color background: bar ? bar.background : Commons.Color.background
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // The GalaxyBudsClient executable, for starting it when it isn't running.
  readonly property string appCommand: String(setting("command", "galaxybudsclient"))
  readonly property int lowBattery: 15

  // ---- Which buds count ------------------------------------------------------
  // Only the buds registered in GalaxyBudsClient, so other headphones never
  // summon the widget. BlueZ connection events come from Quickshell, so a
  // disconnected widget runs no timers or processes.
  readonly property string settingsPath: (Quickshell.env("XDG_DATA_HOME") || (Quickshell.env("HOME") + "/.local/share"))
    + "/GalaxyBudsClient/settings.json"
  property var registeredMacs: []

  FileView {
    id: settingsFile
    path: root.settingsPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.registeredMacs = Model.registeredMacs(text())
    onLoadFailed: root.registeredMacs = []
  }

  readonly property var btDevices: Bluetooth.devices ? Bluetooth.devices.values : []
  readonly property var budsDevice: {
    for (var i = 0; i < btDevices.length; i++) {
      var d = btDevices[i]
      if (d && d.connected && registeredMacs.indexOf(Model.normalizeMac(d.address)) >= 0) return d
    }
    return null
  }
  readonly property bool budsConnected: budsDevice !== null

  visible: budsConnected
  implicitWidth: visible ? button.implicitWidth : 0
  implicitHeight: visible ? button.implicitHeight : 0

  // ---- State read from GalaxyBudsClient ---------------------------------------
  // appState: "unknown" before the first read, "stopped" when the app isn't on
  // the bus, "connecting" while it has no device object, "ready" with data.
  property string appState: "unknown"
  property var device: null
  property string actionError: ""
  property var pendingWrites: ({})

  readonly property bool ready: appState === "ready" && device !== null
  readonly property int lowestBud: Model.lowestBud(device)
  readonly property string displayName: ready && device.name !== ""
    ? device.name
    : (budsDevice ? Model.cleanText(budsDevice.name) : "")
  readonly property var supportedModes: ready ? device.supportedModes : []
  readonly property bool canControlNoise: ready && Model.anyWorn(device)
  readonly property bool ambientAdjustable: ready && device.noiseMode === "AmbientSound" && device.ambientMax > 0

  onBudsConnectedChanged: {
    if (budsConnected) {
      settingsFile.reload()
      refresh()
    } else {
      appState = "unknown"
      device = null
      actionError = ""
      pendingWrites = ({})
      connectNudged = false
      connectNudge.stop()
      if (opened) close()
    }
  }

  onOpenedChanged: {
    if (!opened) return
    cursorActive = false
    cursorRow = ""
    refresh()
  }

  function modeLabel(mode) {
    switch (mode) {
    case "Off": return strings.t("mode.off")
    case "AmbientSound": return strings.t("mode.ambient")
    case "Adaptive": return strings.t("mode.adaptive")
    case "NoiseReduction": return strings.t("mode.anc")
    default: return ""
    }
  }

  function percent(level) {
    return level < 0 ? strings.t("battery.unknown") : strings.t("battery.percent").arg(Commons.I18n.formatNumber(level))
  }

  function refresh() {
    // A read while a write is queued would briefly undo the optimistic value.
    if (!budsConnected || readProc.running || writeProc.running || Object.keys(pendingWrites).length > 0) return
    readProc.generation = writeGeneration
    readProc.running = true
  }

  // Bumped by every write, so a read that began before one is known stale.
  property int writeGeneration: 0

  function queueWrite(kind, args) {
    writeGeneration++
    var next = Object.assign({}, pendingWrites)
    next[kind] = args
    pendingWrites = next
    drainWrites()
  }

  function drainWrites() {
    if (writeProc.running) return
    var kinds = Object.keys(pendingWrites)
    if (kinds.length === 0) {
      refresh()
      return
    }
    var next = Object.assign({}, pendingWrites)
    var args = next[kinds[0]]
    delete next[kinds[0]]
    pendingWrites = next
    writeProc.command = ["busctl", "--user", "call", Model.SERVICE, Model.DEVICE_PATH, Model.DEVICE_IFACE].concat(args)
    writeProc.running = true
  }

  function withDevice(changes) {
    var copy = Object.assign({}, device)
    for (var k in changes) copy[k] = changes[k]
    device = copy
  }

  function setNoiseMode(mode) {
    if (!canControlNoise || supportedModes.indexOf(mode) < 0 || device.noiseMode === mode) return
    withDevice({ noiseMode: mode })
    queueWrite("noise", ["SetNoiseControlMode", "s", mode])
  }

  function setAmbient(level) {
    if (!ambientAdjustable || !canControlNoise) return
    var v =Math.max(0, Math.min(device.ambientMax, Math.round(level)))
    if (v === device.ambientVolume) return
    withDevice({ ambientVolume: v })
    queueWrite("ambient", ["SetAmbientSoundVolume", "i", String(v)])
  }

  function openApp() {
    if (appState === "stopped") {
      Quickshell.execDetached([appCommand])
    } else {
      Quickshell.execDetached(["busctl", "--user", "call", Model.SERVICE, Model.APP_PATH, Model.APP_IFACE, "Activate"])
    }
    close()
  }

  function startApp() {
    Quickshell.execDetached([appCommand, "/StartMinimized"])
    appState = "connecting"
  }

  Process {
    id: readProc
    command: ["busctl", "--user", "--json=short", "call", Model.SERVICE, Model.DEVICE_PATH,
      "org.freedesktop.DBus.Properties", "GetAll", "s", Model.DEVICE_IFACE]
    stdout: StdioCollector { id: readOut; waitForEnd: true }
    stderr: StdioCollector { id: readErr; waitForEnd: true }
    property int generation: 0
    onExited: function(exitCode) {
      if (!root.budsConnected) return
      // A write made while this read ran makes its result stale; read again
      // once the writes are done (refresh() waits for them itself).
      if (generation !== root.writeGeneration) {
        Qt.callLater(root.refresh)
        return
      }
      var parsed = exitCode === 0 ? Model.parseDevice(readOut.text) : null
      if (parsed) {
        root.device = parsed
        root.appState = "ready"
      } else {
        root.device = null
        root.appState = exitCode === 0 ? "connecting" : Model.failureState(readErr.text)
        if (root.appState === "connecting" && !root.connectNudged && !connectNudge.running) connectNudge.start()
      }
    }
  }

  // GalaxyBudsClient gives up after a few attempts when the buds are away at
  // its startup, and doesn't retry when they connect later. If it still hasn't
  // reached them a while after they connected, ask it once to connect; waiting
  // first leaves its own attempt in progress alone.
  property bool connectNudged: false

  Timer {
    id: connectNudge
    interval: 15000
    onTriggered: {
      if (!root.budsConnected || root.appState !== "connecting") return
      root.connectNudged = true
      Quickshell.execDetached(["busctl", "--user", "call", Model.SERVICE, Model.APP_PATH, Model.APP_IFACE,
        "ExecuteAction", "s", "Connect"])
    }
  }

  Process {
    id: writeProc
    stderr: StdioCollector { id: writeErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.actionError = exitCode === 0 ? "" : Model.cleanText(String(writeErr.text || "").replace(/^Call failed:\s*/, ""), 200)
      root.drainWrites()
    }
  }

  // Fast while the panel is open, so touches on the buds show up; slow
  // otherwise, for the bar tooltip's battery levels.
  Timer {
    running: root.budsConnected
    repeat: true
    interval: root.opened ? 2000 : 30000
    onTriggered: root.refresh()
  }

  // ---- Keyboard cursor ----------------------------------------------------------
  // j/k walk the rows, h/l adjust the row under the cursor, Enter/Space
  // activates it. Mouse hover moves the same cursor.
  property bool cursorActive: false
  property string cursorRow: ""

  readonly property var cursorRows: {
    if (appState === "stopped") return ["start"]
    var rows = []
    if (ready && supportedModes.length > 0) rows.push("noise")
    if (ambientAdjustable) rows.push("ambient")
    rows.push("open")
    return rows
  }
  onCursorRowsChanged: if (cursorRows.indexOf(cursorRow) < 0) cursorRow = cursorRows[0]

  function setCursor(key) {
    cursorActive = true
    cursorRow = key
  }

  function moveCursor(dy) {
    var i = cursorRows.indexOf(cursorRow)
    cursorRow = cursorRows[Math.max(0, Math.min(cursorRows.length - 1, (i < 0 ? 0 : i + dy)))]
  }

  function adjustCursor(dx) {
    if (cursorRow === "noise") setNoiseMode(Model.nextMode(supportedModes, device.noiseMode, dx))
    else if (cursorRow === "ambient") setAmbient(device.ambientVolume + dx)
  }

  function activateCursor() {
    switch (cursorRow) {
    case "noise": setNoiseMode(Model.cycleMode(supportedModes, device.noiseMode)); break
    case "open": openApp(); break
    case "start": startApp(); break
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{F184F}"
    active: root.ready && root.lowestBud >= 0 && root.lowestBud <= root.lowBattery
    tooltipText: !root.ready
      ? root.displayName
      : strings.t("tooltip").arg(root.displayName)
          .arg(root.percent(root.device.batteryLeft))
          .arg(root.percent(root.device.batteryRight))
          .arg(root.percent(root.device.batteryCase))
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.openApp()
      else root.toggle()
    }
  }

  // ---- Inline components -----------------------------------------------------------

  component Txt: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  component BatteryStat: Column {
    property string label: ""
    property int level: -1
    property string wear: ""
    spacing: Style.space(1)

    Txt {
      width: parent.width
      horizontalAlignment: Text.AlignHCenter
      text: parent.label
      color: root.dim
      font.pixelSize: Style.font.caption
    }
    Txt {
      width: parent.width
      horizontalAlignment: Text.AlignHCenter
      text: root.percent(parent.level)
      color: parent.level >= 0 && parent.level <= root.lowBattery ? root.urgent : root.foreground
      font.pixelSize: Style.font.subtitle
      font.bold: true
    }
    Txt {
      width: parent.width
      visible: parent.wear !== ""
      horizontalAlignment: Text.AlignHCenter
      text: parent.wear
      color: root.dim
      font.pixelSize: Style.font.caption
    }
  }

  component SectionTitle: PanelSectionHeader {
    foreground: root.foreground
    fontFamily: root.fontFamily
    bottomPadding: Style.space(4)
  }

  readonly property int rowInset: Style.space(6)

  // ---- Panel -------------------------------------------------------------------------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(340))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.setCursor(root.cursorRows[0]); return }
        if (dy !== 0) root.moveCursor(dy)
        else if (dx !== 0) root.adjustCursor(dx)
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") root.refresh()
        else if (t === "o" || t === "O") root.openApp()
        else if (t >= "1" && t <= "9") {
          var mode = root.supportedModes[Number(t) - 1]
          if (mode) root.setNoiseMode(mode)
        }
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(12)

        PanelHero {
          width: parent.width
          title: root.displayName
          meta: root.ready
            ? root.modeLabel(root.device.noiseMode)
            : root.appState === "stopped" ? strings.t("state.stopped")
            : strings.t("state.connecting")
          foreground: root.foreground
          fontFamily: root.fontFamily
          iconComponent: Component {
            Text {
              textFormat: Text.PlainText
              text: "\u{F184F}"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }
          }
        }

        // ---- Not running: the one thing to do is start it
        Column {
          visible: root.appState === "stopped"
          width: parent.width
          spacing: Style.space(8)

          Txt {
            width: parent.width
            wrapMode: Text.WordWrap
            elide: Text.ElideNone
            text: strings.t("state.stoppedHint")
            color: root.dim
            font.pixelSize: Style.font.bodySmall
          }

          Button {
            width: parent.width
            text: strings.t("action.start")
            bordered: true
            hasCursor: root.cursorActive && root.cursorRow === "start"
            foreground: root.foreground
            background: root.background
            accent: root.accent
            fontFamily: root.fontFamily
            onClicked: root.startApp()
            onHovered: function(h) { if (h) root.setCursor("start") }
          }
        }

        // ---- Battery
        Row {
          visible: root.ready
          width: parent.width
          readonly property int cellWidth: Math.floor(width / 3)

          BatteryStat {
            width: parent.cellWidth
            label: strings.t("battery.left")
            level: root.ready ? root.device.batteryLeft : -1
            wear: root.ready ? strings.t(Model.wearKey(root.device.wearLeft)) : ""
          }
          BatteryStat {
            width: parent.cellWidth
            label: strings.t("battery.right")
            level: root.ready ? root.device.batteryRight : -1
            wear: root.ready ? strings.t(Model.wearKey(root.device.wearRight)) : ""
          }
          BatteryStat {
            width: parent.cellWidth
            label: strings.t("battery.case")
            level: root.ready ? root.device.batteryCase : -1
          }
        }

        PanelSeparator { visible: root.ready && root.supportedModes.length > 0; foreground: root.foreground }

        // ---- Noise control
        Column {
          visible: root.ready && root.supportedModes.length > 0
          width: parent.width
          spacing: Style.space(6)

          SectionTitle { text: strings.t("section.noise") }

          Row {
            id: modeRow
            x: root.rowInset
            width: parent.width - root.rowInset * 2
            spacing: Style.spacing.sm
            enabled: root.canControlNoise
            opacity: enabled ? 1 : 0.45
            readonly property int chipWidth: root.supportedModes.length > 0
              ? Math.floor((width - spacing * (root.supportedModes.length - 1)) / root.supportedModes.length)
              : 0

            Repeater {
              model: root.supportedModes

              delegate: Button {
                required property var modelData
                required property int index
                width: index === root.supportedModes.length - 1
                  ? modeRow.width - (modeRow.chipWidth + modeRow.spacing) * index
                  : modeRow.chipWidth
                text: root.modeLabel(modelData)
                tooltipText: strings.t("mode.shortcut").arg(Commons.I18n.formatNumber(index + 1))
                selected: root.ready && root.device.noiseMode === modelData
                hasCursor: root.cursorActive && root.cursorRow === "noise" && selected
                bordered: true
                horizontalPadding: Style.spacing.sm
                foreground: root.foreground
                background: root.background
                accent: root.accent
                fontFamily: root.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: root.setNoiseMode(modelData)
                onHovered: function(h) { if (h) root.setCursor("noise") }
              }
            }
          }

          Txt {
            visible: root.ready && !root.canControlNoise
            x: root.rowInset
            width: parent.width - root.rowInset * 2
            wrapMode: Text.WordWrap
            elide: Text.ElideNone
            text: strings.t("noise.wearHint")
            color: root.dim
            font.pixelSize: Style.font.caption
          }

          // Ambient level, only while ambient sound is on.
          CursorSurface {
            id: ambientRow
            visible: root.ambientAdjustable
            enabled: root.canControlNoise
            opacity: enabled ? 1 : 0.45
            width: parent.width
            implicitHeight: Style.space(30)
            foreground: root.foreground
            accent: root.accent
            hasCursor: root.cursorActive && root.cursorRow === "ambient"

            HoverHandler { onHoveredChanged: if (hovered) root.setCursor("ambient") }

            Txt {
              id: ambientLabel
              anchors.left: parent.left
              anchors.leftMargin: root.rowInset
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("ambient.level")
            }

            PanelSlider {
              id: ambientSlider
              bar: root.bar
              anchors.left: ambientLabel.right
              anchors.leftMargin: Style.space(10)
              anchors.right: ambientValue.left
              anchors.rightMargin: Style.space(6)
              anchors.verticalCenter: parent.verticalCenter
              minimum: 0
              maximum: root.ambientAdjustable ? root.device.ambientMax : 1
              step: 1
              integer: true
              value: root.ambientAdjustable ? root.device.ambientVolume : 0
              onReleased: function(v) { root.setAmbient(v) }
            }

            Txt {
              id: ambientValue
              anchors.right: parent.right
              anchors.rightMargin: root.rowInset
              anchors.verticalCenter: parent.verticalCenter
              text: root.ambientAdjustable
                ? strings.t("ambient.value").arg(Commons.I18n.formatNumber(Math.round(ambientSlider.liveValue)))
                    .arg(Commons.I18n.formatNumber(root.device.ambientMax))
                : ""
              color: root.dim
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }
        }

        Txt {
          visible: root.actionError !== ""
          width: parent.width
          wrapMode: Text.WordWrap
          elide: Text.ElideNone
          text: root.actionError
          color: root.urgent
          font.pixelSize: Style.font.caption
        }

        PanelSeparator { visible: root.appState !== "stopped"; foreground: root.foreground }

        Button {
          visible: root.appState !== "stopped"
          width: parent.width
          text: strings.t("action.open")
          bordered: true
          hasCursor: root.cursorActive && root.cursorRow === "open"
          foreground: root.foreground
          background: root.background
          accent: root.accent
          fontFamily: root.fontFamily
          onClicked: root.openApp()
          onHovered: function(h) { if (h) root.setCursor("open") }
        }
      }
    }
  }
}
