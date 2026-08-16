import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// FluxCast bar widget: one icon + one popup for casting this screen to a
// Miracast TV. Left click opens the panel, right click quick-casts to the
// last TV (or stops an active cast), middle click rescans.

BarWidget {
  id: root
  moduleName: "syntaxboybe.fluxcast"

  property bool casting: false
  property bool streaming: false
  property bool scanning: false
  property string lastPeer: setting("peer", "")
  property string lastPeerName: setting("peerName", "")
  property string monitor: setting("monitor", "eDP-1")
  property var peers: []
  property int elapsedSeconds: 0

  function formatDuration(totalSeconds) {
    var h = Math.floor(totalSeconds / 3600)
    var m = Math.floor((totalSeconds % 3600) / 60)
    var s = totalSeconds % 60
    var mm = m < 10 ? "0" + m : String(m)
    var ss = s < 10 ? "0" + s : String(s)
    return (h > 0 ? h + ":" + mm : String(m)) + ":" + ss
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Panel lifecycle contract for shell routing:
  // omarchy-shell shell summon/hide/toggle <id> maps to these.
  readonly property bool opened: card.open
  readonly property bool popoutSwitchClosing: false

  function open() { card.open = true }
  function close() { card.open = false }
  function toggle() { card.open = !card.open }
  function closeForPopoutSwitch() { card.open = false }

  // ----- persistence (remember the TV across sessions) -----
  function persistPeer(peer, name) {
    if (!root.bar || !root.bar.shell || typeof root.bar.shell.updateEntryInline !== "function") return
    var entry = { id: root.moduleName }
    for (var key in root.settings) if (key !== "id") entry[key] = root.settings[key]
    entry.peer = peer
    entry.peerName = name || ""
    root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  // ----- scan -----
  function startScan() {
    root.peers = []
    root.scanning = true
    scanProc.running = true
  }

  function parseScan(text) {
    var list = []
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var m = lines[i].trim().match(/^\[(\d+)\]\s+(\S+)(.*)$/)
      if (!m) continue
      var mac = m[2]
      var rest = m[3].trim()
      var name = rest
      var via = rest.indexOf(" via ")
      if (via >= 0) name = rest.slice(0, via).trim()
      list.push({ name: name || mac, mac: mac })
    }
    root.peers = list
  }

  // ----- cast control -----
  function startCast(peerMac, peerName, keepOpen) {
    if (!peerMac) return
    root.lastPeer = peerMac
    root.lastPeerName = peerName || peerMac
    root.persistPeer(peerMac, root.lastPeerName)
    root.elapsedSeconds = 0
    root.streaming = false
    castProc.command = ["fluxcast", "--protocol", "wfd", "--wfd-peer", peerMac, "--wfd-monitor", root.monitor]
    castProc.running = true
    root.casting = true
    if (!keepOpen) card.open = false
  }

  function stopCast() {
    if (castProc.running) castProc.signal(15)
    root.casting = false
  }

  function quickToggle() {
    if (root.casting) { root.stopCast(); return }
    if (root.lastPeer) { root.startCast(root.lastPeer, root.lastPeerName); return }
    card.open = true
  }

  // ----- processes -----
  Process {
    id: scanProc
    command: ["fluxcast", "--wfd-scan", "--wfd-timeout", "5"]
    stdout: StdioCollector {
      id: scanOut
      waitForEnd: true
    }
    onExited: function(exitCode, exitStatus) {
      root.parseScan(String(scanOut.text || ""))
      root.scanning = false
    }
  }

  Process {
    id: castProc
    stdout: SplitParser {
      onRead: function(data) {
        if (String(data || "").indexOf("media stream started") !== -1) {
          root.streaming = true
          root.elapsedSeconds = 0
        }
      }
    }
    onExited: function(exitCode, exitStatus) { root.casting = false; root.streaming = false }
  }

  // elapsed cast time — starts once the TV accepts the stream
  Timer {
    interval: 1000
    running: root.streaming
    repeat: true
    onTriggered: root.elapsedSeconds += 1
  }

  // ----- bar icon -----
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\uDB85\uDC83" // md-monitor-share (U+F1483) — monitor with share arrow (Lucide "screen-share")
    tooltipText: root.casting
      ? "Casting — click to stop"
      : (root.lastPeer ? "Cast to TV" : "Cast to TV (no TV selected yet)")
    active: root.casting
    onPressed: function(b) {
      if (b === Qt.RightButton) root.quickToggle()
      else if (b === Qt.MiddleButton) root.startScan()
      else root.toggle()
    }
  }

  IpcHandler {
    target: "syntaxboybe.fluxcast"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
  }

  // ----- popup -----
  PopupCard {
    id: card
    anchorItem: button
    bar: root.bar
    owner: root
    contentWidth: Style.space(300)
    contentHeight: Style.space(300)

    readonly property color fg: root.bar ? root.bar.foreground : Color.foreground
    readonly property color dim: Color.muted

    Column {
      anchors.fill: parent
      spacing: Style.space(10)

      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        Text {
          Layout.alignment: Qt.AlignVCenter
          text: "\uDB81\uDD02" // md-television (U+F0502)
          color: card.fg
          font.family: root.bar ? root.bar.fontFamily : "monospace"
          font.pixelSize: Style.font.title
        }

        Text {
          Layout.fillWidth: true
          Layout.alignment: Qt.AlignVCenter
          text: "FluxCast"
          color: card.fg
          font.family: root.bar ? root.bar.fontFamily : "monospace"
          font.pixelSize: Style.font.title
          elide: Text.ElideRight
        }
      }

      Text {
        width: parent.width
        text: "Cast this screen to a Miracast TV"
        color: card.dim
        font.family: root.bar ? root.bar.fontFamily : "monospace"
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }

      // casting status
      Column {
        width: parent.width
        visible: root.casting
        spacing: Style.space(8)

        Text {
          width: parent.width
          text: root.streaming
            ? "Casting to " + root.lastPeerName + "…"
            : "Waiting for the TV to accept the cast…"
          color: root.streaming
            ? (root.bar ? root.bar.urgent : Color.urgent)
            : card.dim
          font.family: root.bar ? root.bar.fontFamily : "monospace"
          font.pixelSize: Style.font.body
          wrapMode: Text.WordWrap
        }

        Text {
          width: parent.width
          visible: root.streaming
          text: root.formatDuration(root.elapsedSeconds)
          color: card.fg
          font.family: root.bar ? root.bar.fontFamily : "monospace"
          font.pixelSize: Style.font.displayLarge
          horizontalAlignment: Text.AlignHCenter
        }

        CastButton {
          width: parent.width
          icon: "\uDB81\uDCDB" // md-stop (U+F04DB)
          label: "Stop casting"
          accent: true
          onClicked: root.stopCast()
        }
      }

      // reconnect quick action
      CastButton {
        width: parent.width
        visible: !root.casting && root.lastPeer !== ""
        icon: "\uDB81\uDC50" // md-refresh (U+F0450)
        label: "Reconnect to " + root.lastPeerName
        onClicked: root.startCast(root.lastPeer, root.lastPeerName, true)
      }

      // scan action
      CastButton {
        width: parent.width
        visible: !root.casting
        icon: "\uDB80\uDF49" // md-magnify (U+F0349)
        label: root.scanning ? "Scanning…" : "Scan for TVs"
        onClicked: { if (!root.scanning) root.startScan() }
      }

      // device list
      Column {
        width: parent.width
        visible: !root.casting && root.peers.length > 0
        spacing: Style.space(6)

        Text {
          width: parent.width
          text: "Found " + root.peers.length + " device(s)"
          color: card.dim
          font.family: root.bar ? root.bar.fontFamily : "monospace"
          font.pixelSize: Style.font.caption
        }

        Repeater {
          model: root.peers

          CastButton {
            required property var modelData
            width: parent.width
            icon: "\uDB81\uDD02" // md-television (U+F0502)
            label: (modelData.name ? modelData.name + "  ·  " : "") + modelData.mac
            onClicked: root.startCast(modelData.mac, modelData.name)
          }
        }
      }

      // empty hint
      Text {
        width: parent.width
        visible: !root.casting && root.peers.length === 0 && !root.scanning
        text: "No TVs found. Put the TV into Screen Share / Wireless Display mode, then scan again."
        color: card.dim
        font.family: root.bar ? root.bar.fontFamily : "monospace"
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }
    }
  }

  // ----- shared button -----
  component CastButton: Rectangle {
    property string label: ""
    property string icon: ""
    property bool accent: false
    signal clicked()

    implicitHeight: Math.max(30, btnText.implicitHeight + Style.space(12))
    radius: Style.cornerRadius
    color: hoverArea.containsMouse
      ? Style.hoverFill
      : (accent ? Style.selectedAccentFill : "transparent")
    border.width: Style.spacing.hairline
    border.color: accent ? "transparent" : Style.normalBorderColor

    RowLayout {
      anchors.fill: parent
      anchors.leftMargin: Style.space(12)
      anchors.rightMargin: Style.space(12)
      anchors.topMargin: Style.space(6)
      anchors.bottomMargin: Style.space(6)
      spacing: Style.space(8)

      Text {
        Layout.alignment: Qt.AlignVCenter
        visible: parent.parent.icon !== ""
        text: parent.parent.icon
        color: card.fg
        font.family: root.bar ? root.bar.fontFamily : "monospace"
        font.pixelSize: Style.font.body
      }

      Text {
        id: btnText
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        text: parent.parent.label
        color: card.fg
        font.family: root.bar ? root.bar.fontFamily : "monospace"
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
      }
    }

    HoverHandler {
      id: hoverArea
    }

    MouseArea {
      anchors.fill: parent
      onClicked: parent.clicked()
    }
  }
}
