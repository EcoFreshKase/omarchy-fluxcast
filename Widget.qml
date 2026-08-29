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
  property string currentVersion: "1.0.0"
  property string remoteVersion: ""
  property bool updateAvailable: false
  property bool isUpdating: false

  function formatDuration(totalSeconds) {
    var h = Math.floor(totalSeconds / 3600)
    var m = Math.floor((totalSeconds % 3600) / 60)
    var s = totalSeconds % 60
    var mm = m < 10 ? "0" + m : String(m)
    var ss = s < 10 ? "0" + s : String(s)
    if (h > 0) return h + ":" + mm + ":" + ss
    return mm + ":" + ss
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Panel lifecycle contract for shell routing:
  // omarchy-shell shell summon/hide/toggle <id> maps to these.
  readonly property bool opened: card.open
  readonly property bool popoutSwitchClosing: false

  function open() { root.checkForUpdates(); card.open = true }
  function close() { card.open = false }
  function toggle() { if (card.open) card.open = false; else root.open() }
  function closeForPopoutSwitch() { card.open = false }

  function checkForUpdates() {
    if (!updateCheckProc.running) updateCheckProc.running = true
  }

  function triggerUpdate() {
    if (!updateProc.running) {
      root.isUpdating = true
      updateProc.running = true
    }
  }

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
    root.streaming = false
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

  // ----- update processes -----
  Process {
    id: updateCheckProc
    command: ["curl", "-s", "-m", "5", "https://raw.githubusercontent.com/syntaxboybe/omarchy-fluxcast/main/manifest.json"]
    stdout: StdioCollector {
      id: checkOut
      waitForEnd: true
    }
    onExited: function(code) {
      if (code === 0 && checkOut.text.trim() !== "") {
        try {
          var data = JSON.parse(checkOut.text)
          if (data && data.version) {
            root.remoteVersion = String(data.version).trim()
            if (root.remoteVersion !== "" && root.remoteVersion !== root.currentVersion) {
              root.updateAvailable = true
            }
          }
        } catch (e) {}
      }
    }
  }

  Process {
    id: updateProc
    command: ["omarchy", "plugin", "update", "syntaxboybe.fluxcast", "--yes"]
    onExited: function(code) {
      root.isUpdating = false
      if (code === 0) {
        root.updateAvailable = false
        if (root.bar) root.bar.run("omarchy restart shell")
      }
    }
  }

  // elapsed cast time — starts once the TV accepts the stream
  Timer {
    interval: 1000
    running: root.streaming
    repeat: true
    onTriggered: root.elapsedSeconds += 1
  }

  Component.onCompleted: root.checkForUpdates()

  // ----- bar icon -----
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.streaming
      ? "\uDB85\uDC83  " + root.formatDuration(root.elapsedSeconds)
      : "\uDB85\uDC83" // md-monitor-share (U+F1483)
    tooltipText: root.casting
      ? "Casting to " + (root.lastPeerName || "TV") + " (" + root.formatDuration(root.elapsedSeconds) + ") — click to stop"
      : (root.lastPeer ? "Cast to " + root.lastPeerName : "Cast to TV")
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
    contentWidth: Style.space(330)
    contentHeight: Style.space(340)

    readonly property color fg: root.bar ? root.bar.foreground : Color.foreground
    readonly property color dim: Color.muted

    Column {
      anchors.fill: parent
      spacing: Style.space(12)

      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        Text {
          Layout.alignment: Qt.AlignVCenter
          text: "\uDB81\uDD02" // md-television (U+F0502)
          color: "#3b82f6"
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
          font.bold: true
          elide: Text.ElideRight
        }
      }

      // update awareness banner
      Rectangle {
        width: parent.width
        visible: root.updateAvailable
        implicitHeight: Style.space(42)
        radius: Style.cornerRadius
        color: Qt.rgba(0.95, 0.6, 0.1, 0.15)
        border.width: 1
        border.color: "#f59e0b"

        RowLayout {
          anchors.fill: parent
          anchors.leftMargin: Style.space(12)
          anchors.rightMargin: Style.space(12)
          spacing: Style.space(8)

          Text {
            text: "🚀"
            font.pixelSize: Style.font.body
          }

          Column {
            Layout.fillWidth: true
            spacing: Style.space(1)

            Text {
              text: "Update Available: v" + root.remoteVersion
              color: "#fbbf24"
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.bodySmall
              font.bold: true
            }

            Text {
              text: "Current: v" + root.currentVersion
              color: card.dim
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.caption
            }
          }

          Rectangle {
            implicitWidth: updateBtnText.implicitWidth + Style.space(16)
            implicitHeight: Style.space(26)
            radius: Style.space(6)
            color: updateHover.containsMouse ? "#d97706" : "#f59e0b"

            Text {
              id: updateBtnText
              anchors.centerIn: parent
              text: root.isUpdating ? "Updating..." : "Update Now"
              color: "#ffffff"
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.caption
              font.bold: true
            }

            HoverHandler { id: updateHover }
            MouseArea {
              anchors.fill: parent
              onClicked: root.triggerUpdate()
            }
          }
        }
      }

      Text {
        width: parent.width
        text: "Cast screen to Miracast smart TV"
        color: card.dim
        font.family: root.bar ? root.bar.fontFamily : "monospace"
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }

      // ----- Active Cast Hero Card -----
      Column {
        width: parent.width
        visible: root.casting
        spacing: Style.space(12)

        Rectangle {
          width: parent.width
          implicitHeight: Style.space(135)
          radius: Style.cornerRadius + 2
          color: root.streaming ? Qt.rgba(0.93, 0.27, 0.27, 0.1) : Qt.rgba(0.2, 0.6, 1.0, 0.08)
          border.width: 1
          border.color: root.streaming ? "#ef4444" : "#3b82f6"

          Column {
            anchors.fill: parent
            anchors.margins: Style.space(12)
            spacing: Style.space(8)

            RowLayout {
              width: parent.width

              Row {
                spacing: Style.space(6)
                Layout.alignment: Qt.AlignVCenter

                Rectangle {
                  width: 8; height: 8; radius: 4
                  color: root.streaming ? "#ef4444" : "#3b82f6"
                  anchors.verticalCenter: parent.verticalCenter

                  SequentialAnimation on opacity {
                    running: root.casting
                    loops: Animation.Infinite
                    NumberAnimation { from: 1.0; to: 0.3; duration: 800 }
                    NumberAnimation { from: 0.3; to: 1.0; duration: 800 }
                  }
                }

                Text {
                  text: root.streaming ? "LIVE STREAMING" : "CONNECTING TO TV..."
                  color: root.streaming ? "#ef4444" : "#60a5fa"
                  font.family: root.bar ? root.bar.fontFamily : "monospace"
                  font.pixelSize: Style.font.caption - 1
                  font.bold: true
                  font.letterSpacing: 1.1
                }
              }

              // Monitor display badge
              Rectangle {
                Layout.alignment: Qt.AlignVCenter
                implicitWidth: monText.implicitWidth + Style.space(10)
                implicitHeight: Style.space(18)
                radius: Style.space(4)
                color: Qt.rgba(1, 1, 1, 0.1)

                Text {
                  id: monText
                  anchors.centerIn: parent
                  text: root.monitor
                  color: card.fg
                  font.family: root.bar ? root.bar.fontFamily : "monospace"
                  font.pixelSize: Style.font.caption - 1
                }
              }
            }

            // Big Timer Display
            Text {
              width: parent.width
              text: root.streaming ? root.formatDuration(root.elapsedSeconds) : "--:--"
              color: card.fg
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.displayLarge + 4
              font.bold: true
              horizontalAlignment: Text.AlignHCenter
            }

            Text {
              width: parent.width
              text: root.streaming ? "Casting to " + (root.lastPeerName || "TV") : "Waiting for TV response..."
              color: card.dim
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.caption
              horizontalAlignment: Text.AlignHCenter
              elide: Text.ElideRight
            }
          }
        }

        CastButton {
          width: parent.width
          icon: "\uDB81\uDCDB" // md-stop
          label: "Stop Casting"
          accent: true
          onClicked: root.stopCast()
        }
      }

      // reconnect quick action
      CastButton {
        width: parent.width
        visible: !root.casting && root.lastPeer !== ""
        icon: "\uDB81\uDC50" // md-refresh
        label: "Reconnect to " + root.lastPeerName
        onClicked: root.startCast(root.lastPeer, root.lastPeerName, true)
      }

      // scan action
      CastButton {
        width: parent.width
        visible: !root.casting
        icon: "\uDB80\uDF49" // md-magnify
        label: root.scanning ? "Searching for TVs…" : "Scan for TVs"
        onClicked: { if (!root.scanning) root.startScan() }
      }

      // device list
      Column {
        width: parent.width
        visible: !root.casting && root.peers.length > 0
        spacing: Style.space(6)

        Text {
          width: parent.width
          text: "FOUND DEVICES (" + root.peers.length + ")"
          color: card.dim
          font.family: root.bar ? root.bar.fontFamily : "monospace"
          font.pixelSize: Style.font.caption
          font.bold: true
          font.letterSpacing: 1.1
        }

        Repeater {
          model: root.peers

          CastButton {
            required property var modelData
            width: parent.width
            icon: "\uDB81\uDD02" // md-television
            label: (modelData.name ? modelData.name + "  ·  " : "") + modelData.mac
            onClicked: root.startCast(modelData.mac, modelData.name)
          }
        }
      }

      // empty hint
      Text {
        width: parent.width
        visible: !root.casting && root.peers.length === 0 && !root.scanning
        text: "No TVs found. Ensure TV is in Screen Share / Wireless Display mode, then scan."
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

    implicitHeight: Math.max(36, btnText.implicitHeight + Style.space(12))
    radius: Style.cornerRadius
    color: hoverArea.containsMouse
      ? Style.hoverFill
      : (accent ? Qt.rgba(0.93, 0.27, 0.27, 0.15) : "transparent")
    border.width: 1
    border.color: accent ? "#ef4444" : (hoverArea.containsMouse ? Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.2) : Style.normalBorderColor)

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
        color: parent.parent.accent ? "#ef4444" : card.fg
        font.family: root.bar ? root.bar.fontFamily : "monospace"
        font.pixelSize: Style.font.body
      }

      Text {
        id: btnText
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        text: parent.parent.label
        color: parent.parent.accent ? "#ef4444" : card.fg
        font.family: root.bar ? root.bar.fontFamily : "monospace"
        font.pixelSize: Style.font.body
        font.bold: parent.parent.accent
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
