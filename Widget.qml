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
  moduleName: "alex.fluxcast"

  property bool casting: false
  property bool streaming: false
  property bool scanning: false
  property string lastPeer: setting("peer", "")
  property string lastPeerName: setting("peerName", "")
  property string monitor: setting("monitor", "eDP-1")
  property string captureBackend: setting("captureBackend", "auto")
  property string outputRes: setting("outputRes", "")
  property var peers: []
  property int elapsedSeconds: 0
  property string currentVersion: "1.0.0"

  // ----- diagnostics -----
  // Last lines fluxcast printed (stdout + stderr) for the current/last cast,
  // and the first error found in them. Shown in the popup, never as markup.
  readonly property int maxLogLines: 200
  readonly property int maxLineLength: 400
  readonly property int startTimeoutSeconds: 60
  property var logLines: []
  property string lastError: ""
  property bool stopRequested: false
  property bool settingsOpen: false
  property bool errorOpen: false
  readonly property bool hasError: lastError !== ""

  readonly property var captureChoices: [
    { value: "auto", label: "Auto" },
    { value: "portal", label: "Portal" },
    { value: "wf-recorder", label: "wf-recorder" }
  ]
  // ----- per-TV modes -----
  // tvs: { "<mac>": { name, modes: ["1920x1080p30", ...], failed: [...], mode: "" } }
  // `modes` is what the TV reported in its last session, limited to what
  // fluxcast can send; `failed` are modes the TV did not play; `mode` is the
  // user's pick for that TV ("" = let fluxcast choose).
  property var tvs: setting("tvs", ({}))
  readonly property int maxTvs: 20
  readonly property int healthySeconds: 120

  // WFD mode bits fluxcast can send (wfd/constants.py), best last.
  readonly property var knownModes: [
    { id: "1280x720p30",  table: "cea",  bit: 0x00000020 },
    { id: "1280x720p60",  table: "cea",  bit: 0x00000040 },
    { id: "1920x1080p30", table: "cea",  bit: 0x00000080 },
    { id: "1920x1080p60", table: "cea",  bit: 0x00000100 },
    { id: "1920x1200p30", table: "vesa", bit: 0x10000000 },
    { id: "1920x1200p60", table: "vesa", bit: 0x20000000 }
  ]

  // what the current session saw
  property string sessionPeer: ""
  property string sessionMode: ""
  property var sessionModes: []
  property bool sessionNegotiated: false

  readonly property var currentTv: tvEntry(root.lastPeer)
  readonly property string currentTvMode: tvModeFor(root.lastPeer)
  readonly property var resolutionChoices: {
    var tv = root.currentTv
    var list = [{ value: "", label: "Auto", failed: false }]
    var modes = tv && tv.modes ? tv.modes : []
    var failed = tv && tv.failed ? tv.failed : []
    for (var i = 0; i < modes.length; i++)
      list.push({ value: modes[i], label: root.modeLabel(modes[i]), failed: failed.indexOf(modes[i]) !== -1 })
    return list
  }

  function modeLabel(mode) {
    var m = String(mode || "").match(/^(\d+)x(\d+)p(\d+)$/)
    return m ? m[2] + "p" + m[3] : String(mode || "")
  }

  function isKnownMode(mode) {
    for (var i = 0; i < root.knownModes.length; i++) if (root.knownModes[i].id === mode) return true
    return false
  }

  function tvEntry(mac) {
    return mac && root.tvs && root.tvs[mac] ? root.tvs[mac] : null
  }

  // the TV's own pick, else the old global outputRes ("1920x1080" -> p30)
  function tvModeFor(mac) {
    var tv = tvEntry(mac)
    if (tv && typeof tv.mode === "string") return tv.mode
    var legacy = String(root.outputRes || "").match(/^(\d+)x(\d+)$/)
    return legacy ? legacy[1] + "x" + legacy[2] + "p30" : ""
  }

  // copy-on-write update of one TV, so bindings on `tvs` refresh
  function updateTv(mac, change) {
    if (!mac) return
    var next = JSON.parse(JSON.stringify(root.tvs || {}))
    var tv = next[mac] || { name: "", modes: [], failed: [] }
    change(tv)
    tv.name = String(tv.name || "").slice(0, 80)
    tv.modes = (tv.modes || []).filter(root.isKnownMode)
    tv.failed = (tv.failed || []).filter(root.isKnownMode)
    next[mac] = tv
    var macs = Object.keys(next)
    if (macs.length > root.maxTvs) {
      for (var i = 0; i < macs.length && Object.keys(next).length > root.maxTvs; i++)
        if (macs[i] !== mac) delete next[macs[i]]
    }
    root.tvs = next
    root.persist()
  }

  // "wfd_video_formats: 40 00 01 10 000194FF 155575DF ... , 02 10 000194FF 155575DF ..."
  // Each comma-separated entry carries CEA, VESA and HH masks as the first
  // three 8-digit hex fields; a TV can list several profiles, so OR them.
  function parseSinkModes(text) {
    var cea = 0, vesa = 0
    var entries = text.slice(text.indexOf(":") + 1).split(",")
    for (var i = 0; i < entries.length; i++) {
      var masks = entries[i].trim().split(/\s+/).filter(function(t) { return /^[0-9A-Fa-f]{8}$/.test(t) })
      if (masks.length < 2) continue
      cea |= parseInt(masks[0], 16)
      vesa |= parseInt(masks[1], 16)
    }
    var modes = []
    for (var j = 0; j < root.knownModes.length; j++) {
      var k = root.knownModes[j]
      if (((k.table === "vesa" ? vesa : cea) & k.bit) !== 0) modes.push(k.id)
    }
    return modes
  }

  function markMode(mac, mode, failed) {
    if (!mac || !root.isKnownMode(mode)) return
    var tv = tvEntry(mac)
    var already = tv && tv.failed && tv.failed.indexOf(mode) !== -1
    if (already === failed) return
    root.updateTv(mac, function(t) {
      t.failed = (t.failed || []).filter(function(m) { return m !== mode })
      if (failed) t.failed.push(mode)
    })
  }

  function setTvMode(value) {
    if (!root.lastPeer) return
    root.updateTv(root.lastPeer, function(t) {
      t.mode = value
      if (!t.name) t.name = root.lastPeerName
    })
  }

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

  function open() { card.open = true }
  function close() { card.open = false }
  function toggle() { if (card.open) card.open = false; else root.open() }
  function closeForPopoutSwitch() { card.open = false }

  // ----- persistence (TV + settings, stored inline in shell.json) -----
  function persist() {
    if (!root.bar || !root.bar.shell || typeof root.bar.shell.updateEntryInline !== "function") return
    var entry = { id: root.moduleName }
    for (var key in root.settings) if (key !== "id") entry[key] = root.settings[key]
    entry.peer = root.lastPeer
    entry.peerName = root.lastPeerName
    entry.captureBackend = root.captureBackend
    entry.outputRes = root.outputRes
    entry.tvs = root.tvs
    root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function persistPeer(peer, name) {
    root.lastPeer = peer
    root.lastPeerName = name || ""
    root.persist()
  }

  function setCaptureBackend(value) {
    root.captureBackend = value
    root.persist()
  }

  // ----- log + error detection -----
  function resetDiagnostics() {
    root.logLines = []
    root.lastError = ""
    root.errorOpen = false
  }

  function setError(message) {
    if (root.lastError !== "") return // keep the first one: later errors are usually fallout
    root.lastError = message
  }

  function addLog(line) {
    var text = String(line || "")
    if (text.length > root.maxLineLength) text = text.slice(0, root.maxLineLength) + "…"
    var next = root.logLines.concat([text])
    if (next.length > root.maxLogLines) next = next.slice(next.length - root.maxLogLines)
    root.logLines = next

    if (text.indexOf("media stream started") !== -1) {
      root.streaming = true
      root.elapsedSeconds = 0
      return
    }
    // The TV's own mode list comes before negotiation; after it, the same
    // key carries the single mode fluxcast picked, which is not the TV's list.
    if (!root.sessionNegotiated && /wfd_video_formats:\s*[0-9A-Fa-f]{2}\s/.test(text)) {
      var reported = root.parseSinkModes(text)
      if (reported.length > 0) root.sessionModes = reported
      return
    }
    var negotiated = text.match(/Negotiated media mode:\s*(\S+)/)
    if (negotiated) {
      root.sessionNegotiated = true
      root.sessionMode = negotiated[1]
      var modes = root.sessionModes
      var name = root.lastPeerName
      if (modes.length > 0)
        root.updateTv(root.sessionPeer, function(t) { t.modes = modes; if (!t.name) t.name = name })
      return
    }
    // fluxcast marks real failures "ERROR:"; "Warning:" lines are routine.
    // ffmpeg and Python failures come through stderr unprefixed.
    if (/\bERROR\b/.test(text)
        || /Traceback \(most recent call last\)/.test(text)
        || /Error opening (input|output)|Error parsing options|Invalid argument/.test(text)) {
      root.setError(text.trim())
    } else if (/TV disconnected from/.test(text) && !root.stopRequested) {
      if (!root.streaming)
        root.modeFailed("The TV disconnected before the video started.")
      else if (root.elapsedSeconds < root.healthySeconds)
        root.modeFailed("The TV ended the cast after " + root.elapsedSeconds + " s.")
    }
  }

  // The TV gave up on this session: remember the mode as failed for it.
  function modeFailed(message) {
    var mode = root.sessionMode
    if (root.isKnownMode(mode)) {
      root.markMode(root.sessionPeer, mode, true)
      message += " It may not play " + root.modeLabel(mode) + ": pick another resolution under the gear button."
    }
    root.setError(message)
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
    root.persistPeer(peerMac, peerName || peerMac)
    root.elapsedSeconds = 0
    root.streaming = false
    root.stopRequested = false
    root.resetDiagnostics()
    root.sessionPeer = peerMac
    root.sessionMode = ""
    root.sessionModes = []
    root.sessionNegotiated = false
    var cmd = ["fluxcast", "--protocol", "wfd", "--wfd-peer", peerMac, "--wfd-monitor", root.monitor]
    if (root.captureBackend && root.captureBackend !== "auto") cmd.push("--wfd-capture-backend", root.captureBackend)
    var mode = String(root.tvModeFor(peerMac)).match(/^(\d+)x(\d+)p(\d+)$/)
    if (mode) cmd.push("--output-res", mode[1] + "x" + mode[2], "--fps", mode[3])
    root.addLog("$ " + cmd.join(" "))
    castProc.command = cmd
    castProc.running = true
    root.casting = true
    if (!keepOpen) card.open = false
  }

  function stopCast() {
    root.stopRequested = true
    if (castProc.running) castProc.signal(15)
    root.casting = false
    root.streaming = false
  }

  function quickToggle() {
    if (root.casting) { root.stopCast(); return }
    if (root.lastPeer) { root.startCast(root.lastPeer, root.lastPeerName); return }
    card.open = true
  }

  function showError() {
    root.errorOpen = true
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
    // Python block-buffers a pipe; without this the status and errors
    // arrive in bursts or only when fluxcast exits.
    environment: ({ PYTHONUNBUFFERED: "1" })
    stdout: SplitParser { onRead: function(data) { root.addLog(data) } }
    stderr: SplitParser { onRead: function(data) { root.addLog(data) } }
    onExited: function(exitCode, exitStatus) {
      if (!root.stopRequested) {
        if (exitCode !== 0) root.setError("fluxcast exited with code " + exitCode + ".")
        else if (!root.streaming) root.setError("fluxcast stopped before the video started.")
      }
      root.casting = false
      root.streaming = false
    }
  }

  // elapsed cast time — starts once the TV accepts the stream
  Timer {
    interval: 1000
    running: root.streaming
    repeat: true
    onTriggered: {
      root.elapsedSeconds += 1
      // a cast that runs this long shows the mode works on this TV
      if (root.elapsedSeconds === root.healthySeconds) root.markMode(root.sessionPeer, root.sessionMode, false)
    }
  }

  // a cast that never gets to "media stream started" is a failure too
  Timer {
    interval: root.startTimeoutSeconds * 1000
    running: root.casting && !root.streaming && !root.hasError
    onTriggered: root.modeFailed("The TV has not started playing after " + root.startTimeoutSeconds + " seconds.")
  }

  // copies the log as argv (no shell), so log text is never interpreted
  Process { id: copyProc }

  // ----- bar icon -----
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.streaming
      ? "󱒃  " + root.formatDuration(root.elapsedSeconds)
      : "󱒃" // md-monitor-share (U+F1483)
    tooltipText: root.hasError
      ? "FluxCast: something went wrong. Click the ! for details."
      : root.casting
        ? "Casting to " + (root.lastPeerName || "TV") + " (" + root.formatDuration(root.elapsedSeconds) + ") — click to stop"
        : (root.lastPeer ? "Cast to " + root.lastPeerName : "Cast to TV")
    active: root.casting
    onPressed: function(b) {
      if (b === Qt.RightButton) root.quickToggle()
      else if (b === Qt.MiddleButton) root.startScan()
      else root.toggle()
    }
  }

  // red "!" on the bar icon while there is an unread error
  ErrorBadge {
    visible: root.hasError
    size: Math.round(Math.min(button.height, button.width) * 0.5)
    anchors.top: button.top
    anchors.right: button.right
    onClicked: root.showError()
  }

  IpcHandler {
    target: "alex.fluxcast"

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
    contentHeight: card.fittedContentHeight(content.implicitHeight)

    readonly property color fg: root.bar ? root.bar.foreground : Color.foreground
    readonly property color dim: Color.muted
    readonly property color errorColor: "#ef4444"

    Flickable {
      anchors.fill: parent
      contentWidth: width
      contentHeight: content.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      interactive: contentHeight > height

      Column {
        id: content
        width: parent.width
        spacing: Style.space(12)

        RowLayout {
          width: parent.width
          spacing: Style.space(8)

          Text {
            Layout.alignment: Qt.AlignVCenter
            text: "󰔂" // md-television (U+F0502)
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

          ErrorBadge {
            Layout.alignment: Qt.AlignVCenter
            visible: root.hasError
            size: Style.space(22)
            onClicked: root.errorOpen = !root.errorOpen
          }

          IconButton {
            Layout.alignment: Qt.AlignVCenter
            glyph: "󰒓" // md-cog (U+F0493)
            highlighted: root.settingsOpen
            onClicked: root.settingsOpen = !root.settingsOpen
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

        // ----- Error details -----
        Rectangle {
          width: parent.width
          visible: root.hasError && root.errorOpen
          implicitHeight: errorColumn.implicitHeight + Style.space(20)
          radius: Style.cornerRadius
          color: Qt.rgba(0.93, 0.27, 0.27, 0.1)
          border.width: 1
          border.color: card.errorColor

          Column {
            id: errorColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Style.space(10)
            spacing: Style.space(8)

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: "WHAT WENT WRONG"
              color: card.errorColor
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.caption - 1
              font.bold: true
              font.letterSpacing: 1.1
            }

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.lastError
              color: card.fg
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.caption
              wrapMode: Text.WrapAnywhere
            }

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: "LOG (LAST " + Math.min(root.logLines.length, 40) + " LINES)"
              color: card.dim
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.caption - 1
              font.bold: true
              font.letterSpacing: 1.1
            }

            Rectangle {
              width: parent.width
              height: Math.min(logText.implicitHeight + Style.space(12), Style.space(170))
              radius: Style.space(4)
              color: Qt.rgba(0, 0, 0, 0.25)

              Flickable {
                id: logFlick
                anchors.fill: parent
                anchors.margins: Style.space(6)
                contentWidth: width
                contentHeight: logText.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                onContentHeightChanged: contentY = Math.max(0, contentHeight - height)

                Text {
                  id: logText
                  width: logFlick.width
                  textFormat: Text.PlainText
                  text: root.logLines.slice(-40).join("\n")
                  color: card.fg
                  font.family: "monospace"
                  font.pixelSize: Style.font.caption - 2
                  wrapMode: Text.WrapAnywhere
                }
              }
            }

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              CastButton {
                Layout.fillWidth: true
                icon: "󰆏" // md-content-copy (U+F018F)
                label: "Copy log"
                onClicked: {
                  copyProc.command = ["wl-copy", "--", root.logLines.join("\n")]
                  copyProc.running = true
                }
              }

              CastButton {
                Layout.fillWidth: true
                icon: "󰅖" // md-close (U+F0156)
                label: "Dismiss"
                onClicked: root.resetDiagnostics()
              }
            }
          }
        }

        // ----- Settings -----
        Rectangle {
          width: parent.width
          visible: root.settingsOpen
          implicitHeight: settingsColumn.implicitHeight + Style.space(20)
          radius: Style.cornerRadius
          color: "transparent"
          border.width: 1
          border.color: Style.normalBorderColor

          Column {
            id: settingsColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Style.space(10)
            spacing: Style.space(8)

            SectionLabel { text: "CAPTURE METHOD" }
            ChoiceRow {
              choices: root.captureChoices
              current: root.captureBackend
              onPicked: function(value) { root.setCaptureBackend(value) }
            }

            SectionLabel {
              text: root.lastPeer ? "RESOLUTION FOR " + (root.lastPeerName || root.lastPeer).toUpperCase() : "RESOLUTION"
              elide: Text.ElideRight
            }
            ChoiceRow {
              visible: root.lastPeer !== ""
              choices: root.resolutionChoices
              current: root.currentTvMode
              onPicked: function(value) { root.setTvMode(value) }
            }
            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: !root.lastPeer
                ? "Scan and connect to a TV to see the resolutions it supports."
                : (!root.currentTv || !root.currentTv.modes || root.currentTv.modes.length === 0)
                  ? "Connect once to see what this TV supports. Until then, fluxcast picks."
                  : (root.currentTv.failed && root.currentTv.failed.length > 0)
                    ? "Reported by the TV. ⚠ = the TV did not play it last time."
                    : "Reported by the TV. Auto lets fluxcast pick."
              color: card.dim
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.caption - 1
              wrapMode: Text.WordWrap
            }

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.casting ? "Changes apply to the next cast." : "Portal asks which screen to share on each cast."
              color: card.dim
              font.family: root.bar ? root.bar.fontFamily : "monospace"
              font.pixelSize: Style.font.caption - 1
              wrapMode: Text.WordWrap
            }
          }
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
                    textFormat: Text.PlainText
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
                textFormat: Text.PlainText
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
            icon: "󰓛" // md-stop
            label: "Stop Casting"
            accent: true
            onClicked: root.stopCast()
          }
        }

        // reconnect quick action
        CastButton {
          width: parent.width
          visible: !root.casting && root.lastPeer !== ""
          icon: "󰑐" // md-refresh
          label: "Reconnect to " + root.lastPeerName
          onClicked: root.startCast(root.lastPeer, root.lastPeerName, true)
        }

        // scan action
        CastButton {
          width: parent.width
          visible: !root.casting
          icon: "󰍉" // md-magnify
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
              icon: "󰔂" // md-television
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
  }

  // ----- shared components -----
  component SectionLabel: Text {
    width: parent ? parent.width : implicitWidth
    textFormat: Text.PlainText
    color: card.dim
    font.family: root.bar ? root.bar.fontFamily : "monospace"
    font.pixelSize: Style.font.caption - 1
    font.bold: true
    font.letterSpacing: 1.1
  }

  // a grid of mutually exclusive choices, three per row; emits picked(value).
  // A choice with `failed: true` gets a warning mark and a red border.
  component ChoiceRow: GridLayout {
    id: choiceRow
    property var choices: []
    property string current: ""
    signal picked(string value)

    width: parent ? parent.width : implicitWidth
    columns: 3
    columnSpacing: Style.space(6)
    rowSpacing: Style.space(6)

    Repeater {
      model: choiceRow.choices

      Rectangle {
        required property var modelData
        readonly property bool selected: modelData.value === choiceRow.current

        readonly property bool failed: modelData.failed === true

        Layout.fillWidth: true
        Layout.preferredWidth: 1 // equal columns regardless of label length
        implicitHeight: Math.max(30, choiceText.implicitHeight + Style.space(10))
        radius: Style.cornerRadius
        color: selected ? Qt.rgba(0.23, 0.51, 0.96, 0.18) : (choiceHover.hovered ? Style.hoverFill : "transparent")
        border.width: 1
        border.color: failed ? card.errorColor : (selected ? "#3b82f6" : Style.normalBorderColor)

        Text {
          id: choiceText
          anchors.centerIn: parent
          width: parent.width - Style.space(8)
          horizontalAlignment: Text.AlignHCenter
          textFormat: Text.PlainText
          text: (failed ? "⚠ " : "") + modelData.label
          color: failed ? card.errorColor : card.fg
          font.family: root.bar ? root.bar.fontFamily : "monospace"
          font.pixelSize: Style.font.caption
          font.bold: selected
          elide: Text.ElideRight
        }

        HoverHandler { id: choiceHover; cursorShape: Qt.PointingHandCursor }
        TapHandler { onTapped: choiceRow.picked(modelData.value) }
      }
    }
  }

  // round red "!" that opens the error details
  component ErrorBadge: Rectangle {
    id: badge
    property real size: 14
    signal clicked()

    implicitWidth: size
    implicitHeight: size
    width: size
    height: size
    radius: size / 2
    color: card.errorColor
    border.width: 1
    border.color: Qt.rgba(0, 0, 0, 0.35)

    Text {
      anchors.centerIn: parent
      text: "!"
      color: "white"
      font.family: root.bar ? root.bar.fontFamily : "monospace"
      font.pixelSize: Math.max(8, Math.round(badge.size * 0.72))
      font.bold: true
    }

    HoverHandler { cursorShape: Qt.PointingHandCursor }
    TapHandler { onTapped: badge.clicked() }
  }

  // small square glyph button for the popup header
  component IconButton: Rectangle {
    id: iconBtn
    property string glyph: ""
    property bool highlighted: false
    signal clicked()

    implicitWidth: Style.space(28)
    implicitHeight: Style.space(28)
    radius: Style.cornerRadius
    color: highlighted ? Qt.rgba(0.23, 0.51, 0.96, 0.18) : (iconHover.hovered ? Style.hoverFill : "transparent")
    border.width: 1
    border.color: highlighted ? "#3b82f6" : Style.normalBorderColor

    Text {
      anchors.centerIn: parent
      text: iconBtn.glyph
      color: card.fg
      font.family: root.bar ? root.bar.fontFamily : "monospace"
      font.pixelSize: Style.font.body
    }

    HoverHandler { id: iconHover; cursorShape: Qt.PointingHandCursor }
    TapHandler { onTapped: iconBtn.clicked() }
  }

  component CastButton: Rectangle {
    property string label: ""
    property string icon: ""
    property bool accent: false
    signal clicked()

    implicitHeight: Math.max(36, btnText.implicitHeight + Style.space(12))
    radius: Style.cornerRadius
    color: hoverArea.hovered
      ? Style.hoverFill
      : (accent ? Qt.rgba(0.93, 0.27, 0.27, 0.15) : "transparent")
    border.width: 1
    border.color: accent ? "#ef4444" : (hoverArea.hovered ? Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.2) : Style.normalBorderColor)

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
        textFormat: Text.PlainText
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
