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
  property var pendingWrites: ({})
  // The last failed write: which control ("noise"/"ambient") and why.
  property string errorKind: ""
  property string errorDetail: ""

  readonly property bool ready: appState === "ready" && device !== null
  // Just after Start, while the app boots and isn't on the bus yet.
  readonly property bool starting: startingGrace.running
  readonly property int lowestBud: Model.lowestBud(device)
  readonly property bool lowBatteryNow: ready && lowestBud >= 0 && lowestBud <= lowBattery
  readonly property string displayName: {
    var name = ready ? device.name : ""
    if (name === "" && budsDevice) name = Model.cleanText(budsDevice.name)
    return name !== "" ? name : strings.t("fallbackName")
  }
  readonly property var supportedModes: ready ? device.supportedModes : []
  readonly property bool canControlNoise: ready && Model.anyWorn(device)
  readonly property bool ambientAdjustable: ready && device.noiseMode === "AmbientSound" && device.ambientMax > 0
  readonly property bool showConnect: appState === "connecting" && !starting
  // A Connect request is out and hasn't had time to land yet.
  readonly property bool connectTrying: connectAttempt.running
  // Start was pressed but the app never showed up on the bus.
  property bool startFailed: false

  function clearError() {
    errorKind = ""
    errorDetail = ""
  }

  onBudsConnectedChanged: {
    if (budsConnected) {
      settingsFile.reload()
      refresh()
    } else {
      appState = "unknown"
      device = null
      clearError()
      pendingWrites = ({})
      startingGrace.stop()
      startFailed = false
      if (opened) close()
    }
  }

  onAppStateChanged: {
    if (appState !== "ready") clearError()
    if (appState !== "stopped") startFailed = false
    // Each stretch of "connecting" gets its own automatic attempt.
    if (appState !== "connecting") {
      connectNudged = false
      connectNudge.stop()
      connectAttempt.stop()
    }
  }

  onOpenedChanged: {
    if (!opened) return
    // A keybinding can ask to open the panel while the buds are away; there's
    // nothing to show, so it stays shut like the hidden icon.
    // Deferred: closing inside this handler re-enters the `opened` binding.
    if (!budsConnected) {
      Qt.callLater(root.close)
      return
    }
    cursorActive = false
    cursorRow = ""
    clearError()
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

  // The hero's one-line status, which the hero capitalises.
  function heroMeta() {
    if (ready) {
      switch (device.noiseMode) {
      case "Off": return strings.t("meta.off")
      case "AmbientSound": return strings.t("meta.ambient")
      case "Adaptive": return strings.t("meta.adaptive")
      case "NoiseReduction": return strings.t("meta.anc")
      default: return strings.t("meta.connected")
      }
    }
    if (appState === "stopped") return strings.t("meta.stopped")
    if (starting) return strings.t("meta.starting")
    // The app has given up and nothing else is trying.
    if (connectNudged && !connectTrying) return strings.t("meta.notConnected")
    return strings.t("meta.connecting")
  }

  function barTooltip() {
    var parts = [displayName]
    if (ready) {
      var mode = modeLabel(device.noiseMode)
      if (mode !== "") parts.push(mode)
      parts.push(strings.t("tooltip.left").arg(percent(device.batteryLeft)))
      parts.push(strings.t("tooltip.right").arg(percent(device.batteryRight)))
      if (device.batteryCase >= 0) parts.push(strings.t("tooltip.case").arg(percent(device.batteryCase)))
    } else {
      parts.push(heroMeta())
    }
    return parts.join(" · ")
  }

  function wearText(wearState) {
    var key = Model.wearKey(wearState)
    return key !== "" ? strings.t(key) : ""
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
    writeProc.kind = kinds[0]
    writeProc.command =["busctl", "--user", "call", Model.SERVICE, Model.DEVICE_PATH, Model.DEVICE_IFACE].concat(args)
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
    var v = Math.max(0, Math.min(device.ambientMax, Math.round(level)))
    if (v === device.ambientVolume) return
    withDevice({ ambientVolume: v })
    queueWrite("ambient", ["SetAmbientSoundVolume", "i", String(v)])
  }

  function openApp() {
    // No window to bring up yet while the app boots.
    if (starting) return
    if (appState === "stopped") {
      Quickshell.execDetached([appCommand])
      beginStarting()
    } else {
      Quickshell.execDetached(["busctl", "--user", "call", Model.SERVICE, Model.APP_PATH, Model.APP_IFACE, "Activate"])
    }
    close()
  }

  function startApp() {
    Quickshell.execDetached([appCommand, "/StartMinimized"])
    beginStarting()
    // The Start button goes away; don't let a repeated Enter hit what replaces it.
    cursorActive = false
  }

  // The app was just launched: wait for it on the bus instead of reporting it stopped.
  function beginStarting() {
    startFailed = false
    startingGrace.restart()
    appState = "connecting"
  }

  // Ask the app to connect (it ignores this while an attempt is running). A
  // manual press stands in for the automatic one.
  function connectNow() {
    connectNudge.stop()
    connectNudged = true
    connectAttempt.restart()
    Quickshell.execDetached(["busctl", "--user", "call", Model.SERVICE, Model.APP_PATH, Model.APP_IFACE,
      "ExecuteAction", "s", "Connect"])
  }

  // Stopped as soon as the app shows up on the bus; firing means it never did.
  Timer {
    id: startingGrace
    interval: 15000
    onTriggered: {
      if (root.appState !== "connecting") return
      root.appState = "stopped"
      root.startFailed = true
    }
  }

  // How long a Connect request gets before the panel says it didn't work.
  Timer {
    id: connectAttempt
    interval: 15000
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
        startingGrace.stop()
      } else {
        root.device = null
        var next = exitCode === 0 ? "connecting" : Model.failureState(readErr.text)
        if (next === "connecting") startingGrace.stop()
        // A just-started app isn't on the bus for a few seconds; don't flash "not running".
        else if (next === "stopped" && root.starting) next = "connecting"
        root.appState = next
        // Not while the app boots: its own startup attempt gets the full wait once it's up.
        if (next === "connecting" && !root.starting && !root.connectNudged && !connectNudge.running) connectNudge.start()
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
      root.connectNow()
    }
  }

  Process {
    id: writeProc
    property string kind: ""
    stderr: StdioCollector { id: writeErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) {
        root.clearError()
      } else {
        root.errorKind = kind
        root.errorDetail = Model.cleanText(String(writeErr.text || "").replace(/^Call failed:\s*/, ""), 100)
      }
      root.drainWrites()
    }
  }

  // Fast while the panel is open, so touches on the buds show up, and while
  // waiting on a start or a connect, whose timeouts need fresh reads; slow
  // otherwise, for the bar tooltip's battery levels.
  Timer {
    running: root.budsConnected
    repeat: true
    interval: root.opened || root.starting || root.connectTrying ? 2000 : 30000
    onTriggered: root.refresh()
  }

  // ---- Keyboard cursor ----------------------------------------------------------
  // j/k walk the rows, h/l adjust the row under the cursor, Enter/Space
  // activates it. Mouse hover moves the same cursor.
  property bool cursorActive: false
  property string cursorRow: ""

  // Only rows that do something: disabled controls are skipped.
  readonly property var cursorRows: {
    if (appState === "stopped") return ["start"]
    // Nothing to do while the app boots.
    if (starting) return []
    var rows = []
    if (showConnect && !connectTrying) rows.push("connect")
    if (canControlNoise && supportedModes.length > 0) rows.push("noise")
    if (canControlNoise && ambientAdjustable) rows.push("ambient")
    rows.push("open")
    return rows
  }
  // When the row under the cursor goes away, hide the cursor rather than move
  // it onto a control a repeated key would then trigger.
  onCursorRowsChanged: {
    if (cursorRows.indexOf(cursorRow) >= 0) return
    cursorActive = false
    cursorRow = ""
  }

  function setCursor(key) {
    cursorActive = true
    cursorRow = key
  }

  function moveCursor(dy) {
    if (cursorRows.length === 0) return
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
    case "connect": connectNow(); break
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{F184F}"
    active: root.lowBatteryNow
    dimmed: root.appState === "stopped"
    tooltipText: root.barTooltip()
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

  // One battery reading. An unknown level is dim, so it doesn't read as data;
  // the caption under it says where the bud is, or why there's no reading.
  component BatteryStat: Column {
    property string label: ""
    property int level: -1
    property string caption: ""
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
      color: parent.level < 0 ? root.dim
        : parent.level <= root.lowBattery ? root.urgent : root.foreground
      font.pixelSize: Style.font.subtitle
      font.bold: true
    }
    // Always laid out, so the three columns end on the same line.
    Txt {
      width: parent.width
      horizontalAlignment: Text.AlignHCenter
      text: parent.caption !== "" ? parent.caption : " "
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
    // Never drawn without buds, even for the moment before the close lands.
    open: root.opened && root.budsConnected
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) {
          if (root.cursorRows.length > 0) root.setCursor(root.cursorRows[0])
          return
        }
        if (dy !== 0) root.moveCursor(dy)
        else if (dx !== 0) root.adjustCursor(dx)
      }
      onActivateRequested: {
        // When the app isn't running, Start is the only thing to do: Enter does it
        // without a cursor first. Nowhere else, so a repeated Enter can't misfire.
        if (!root.cursorActive && root.appState === "stopped") root.setCursor("start")
        if (root.cursorActive) root.activateCursor()
      }
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") root.refresh()
        else if ((t === "o" || t === "O") && !root.starting) root.openApp()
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
          meta: root.heroMeta()
          foreground: root.foreground
          fontFamily: root.fontFamily
          iconComponent: Component {
            Text {
              textFormat: Text.PlainText
              text: "\u{F184F}"
              color: root.lowBatteryNow ? root.urgent : root.foreground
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

          Txt {
            visible: root.startFailed
            width: parent.width
            wrapMode: Text.WordWrap
            elide: Text.ElideNone
            text: strings.t("state.startFailed")
            color: root.urgent
            font.pixelSize: Style.font.caption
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

        // ---- Running, but not connected to the buds (yet)
        Column {
          visible: root.appState === "connecting"
          width: parent.width
          spacing: Style.space(8)

          Txt {
            width: parent.width
            wrapMode: Text.WordWrap
            elide: Text.ElideNone
            text: root.starting ? strings.t("state.startingHint")
              : root.connectTrying ? strings.t("state.tryingHint")
              : root.connectNudged ? strings.t("state.stuckHint")
              : strings.t("state.connectingHint")
            color: root.dim
            font.pixelSize: Style.font.bodySmall
          }

          Button {
            visible: root.showConnect
            enabled: !root.connectTrying
            opacity: enabled ? 1 : 0.45
            width: parent.width
            text: root.connectTrying ? strings.t("action.connecting") : strings.t("action.connect")
            bordered: true
            hasCursor: root.cursorActive && root.cursorRow === "connect"
            foreground: root.foreground
            background: root.background
            accent: root.accent
            fontFamily: root.fontFamily
            onClicked: root.connectNow()
            onHovered: function(h) { if (h) root.setCursor("connect") }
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
            caption: root.ready ? root.wearText(root.device.wearLeft) : ""
          }
          BatteryStat {
            width: parent.cellWidth
            label: strings.t("battery.right")
            level: root.ready ? root.device.batteryRight : -1
            caption: root.ready ? root.wearText(root.device.wearRight) : ""
          }
          BatteryStat {
            width: parent.width - parent.cellWidth * 2
            label: strings.t("battery.case")
            level: root.ready ? root.device.batteryCase : -1
            caption: root.ready && root.device.batteryCase < 0 ? strings.t("battery.caseUnknown") : ""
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
                tooltipText: strings.t("mode.shortcut").arg(String(index + 1))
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
              anchors.leftMargin: Style.spacing.controlPaddingX
              anchors.verticalCenter: parent.verticalCenter
              width: Math.min(implicitWidth, ambientRow.width * 0.4)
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
              tickCount: root.ambientAdjustable ? root.device.ambientMax + 1 : 0
              value: root.ambientAdjustable ? root.device.ambientVolume : 0
              onReleased: function(v) { root.setAmbient(v) }
            }

            // Shown 1-based: the lowest level still lets sound in, so "0" would read as off.
            Txt {
              id: ambientValue
              anchors.right: parent.right
              anchors.rightMargin: Style.spacing.controlPaddingX
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(36)
              horizontalAlignment: Text.AlignRight
              text: root.ambientAdjustable
                ? strings.t("ambient.value").arg(Commons.I18n.formatNumber(Math.round(ambientSlider.liveValue) + 1))
                    .arg(Commons.I18n.formatNumber(root.device.ambientMax + 1))
                : ""
              color: root.dim
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }

          // Below every control it explains, so the dimmed group reads as one.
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
        }

        Txt {
          visible: root.ready && root.errorKind !== ""
          width: parent.width
          wrapMode: Text.WordWrap
          elide: Text.ElideNone
          text: {
            var key = root.errorKind === "ambient" ? "error.ambient" : "error.noise"
            return root.errorDetail !== ""
              ? strings.t(key + "Detail").arg(root.errorDetail)
              : strings.t(key)
          }
          color: root.urgent
          font.pixelSize: Style.font.caption
        }

        PanelSeparator { visible: root.appState !== "stopped" && !root.starting; foreground: root.foreground }

        // A quiet way out to everything else, lighter than the controls above it.
        // Hidden while the app boots, when there's no window to bring up yet.
        Button {
          visible: root.appState !== "stopped" && !root.starting
          width: parent.width
          text: strings.t("action.open")
          tooltipText: strings.t("action.openShortcut")
          fontSize: Style.font.bodySmall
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
