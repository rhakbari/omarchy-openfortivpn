import QtQuick
import Quickshell
import Quickshell.Io

// State and process plumbing for the FortiVPN widget. Everything the panel
// renders is derived here; the panel itself stays declarative.
//
// Reads are unprivileged (ofv-query). Writes go through systemd or pkexec and
// raise a polkit prompt, so a mutating call can sit pending for as long as the
// user takes to type a password -- hence the generous helper-side timeouts.
Item {
  id: service
  visible: false

  property string profileFilter: ""
  property int refreshInterval: 5000
  property string queryHelper: ""
  property string depsHelper: ""

  // Dependency state. Optimistic defaults keep the panel from flashing a
  // "setup required" card during the first check on a healthy system.
  property bool depsChecked: false
  property bool hasOpenfortivpn: true
  property bool hasUnit: true
  property bool depsInstallable: true
  property string depsVersion: ""
  property string depsOutput: ""

  // State of the privileged helpers: "yes", "stale" (the plugin was updated and
  // ofv-setup has not been re-run) or "no". Until they are installed into their
  // root-owned directory there is nothing safe to hand pkexec, so import,
  // rename and delete are blocked and the panel points at ofv-setup instead.
  // Optimistic default, for the same reason the others are.
  property string helpersState: "yes"
  property string setupCommand: ""
  readonly property bool helpersReady: helpersState === "yes"

  // Kept to the backend alone: connect, disconnect and the boot toggle go
  // through systemd, not pkexec, so they still work with the helpers missing.
  readonly property bool depsOk: hasOpenfortivpn && hasUnit
  readonly property bool depsInstalling: depsInstallProcess.running

  property var profiles: []
  property var connectionInfo: ({})
  property string lastError: ""
  property string busyName: ""
  property bool queryAvailable: true

  // Import is a two-phase flow: pick a file, name it, then install it. The
  // panel drives the middle step, so the picked path is parked here.
  property string pendingImportPath: ""
  property string pendingImportName: ""

  // SAML: the profile whose sign-in page should be opened as soon as the
  // tunnel announces it. Set by an explicit Connect only, so an automatic
  // restart or a start-at-boot profile never opens a browser by itself.
  property string loginRequested: ""

  // Edit form. ofv-edit stays running from the authorization prompt until the
  // form is saved or cancelled; editingName is set once it has sent the values.
  property string editingName: ""
  property var editValues: ({})
  property bool editSaving: false

  // Whether late stderr from the current write should be ignored, because it
  // succeeded or was cancelled. Exit and end-of-stream arrive in either order.
  property bool muteErrors: false
  // Only an error raised by the status poll is cleared by the next good poll.
  property bool errorFromPoll: false

  property string listOutput: ""
  property string pickOutput: ""
  property bool listTimedOut: false
  property var listExitCode: null
  property bool listStreamFinished: false

  readonly property bool actionRunning: actionProcess.running
  readonly property bool pickRunning: pickProcess.running
  readonly property bool installRunning: installProcess.running
  readonly property bool removeRunning: removeProcess.running
  readonly property bool renameRunning: renameProcess.running
  readonly property bool cancelRunning: cancelProcess.running
  readonly property bool editRunning: editProcess.running
  readonly property bool anyWriteRunning: actionRunning || installRunning
    || removeRunning || renameRunning || cancelRunning || editRunning

  readonly property int connectedCount: {
    var n = 0
    for (var i = 0; i < profiles.length; i++) if (profiles[i].active) n++
    return n
  }
  readonly property string activeName: {
    for (var i = 0; i < profiles.length; i++) if (profiles[i].active) return profiles[i].name
    return ""
  }
  readonly property string connectingName: {
    for (var i = 0; i < profiles.length; i++) if (profiles[i].connecting) return profiles[i].name
    return ""
  }
  readonly property bool anyFailed: {
    for (var i = 0; i < profiles.length; i++) if (profiles[i].failed) return true
    return false
  }

  // Live tunnel throughput, sampled once a second from the ppp interface's
  // sysfs counters while a tunnel is up. Rates are bytes/sec; each history
  // holds the last trafficSamples rates, oldest first.
  property int trafficSamples: 60
  property real rxRate: 0
  property real txRate: 0
  property real rxTotal: 0
  property real txTotal: 0
  property var rxHistory: []
  property var txHistory: []
  property var _lastTraffic: null
  readonly property string trafficIface: {
    var iface = String(connectionInfo["interface"] || "")
    return /^[A-Za-z0-9._-]{1,15}$/.test(iface) ? iface : ""
  }
  onTrafficIfaceChanged: resetTraffic()

  readonly property string loginName: {
    for (var i = 0; i < profiles.length; i++) if (profiles[i].loginUrl !== "") return profiles[i].name
    return ""
  }

  signal editReady()
  signal importReady(string path, string suggestedName)
  signal dependenciesInstalled()

  function boundedText(value, limit) {
    var s = String(value || "")
    return s.length > limit ? s.substring(0, limit) : s
  }

  // Strip control characters so helper output can never garble the panel.
  function boundedField(value, limit) {
    return boundedText(value, limit).replace(/[\u0000-\u001F\u007F]/g, "")
  }

  function setError(value) {
    errorFromPoll = false
    lastError = boundedText(value, 4096).trim()
  }

  function beginWrite() { muteErrors = false; setError("") }
  function endWrite(code) { if (code === 0) { muteErrors = true; setError("") } }
  function writeError(text) { if (!muteErrors && String(text).trim() !== "") setError(text) }

  function parseProfiles(text) {
    var out = []
    var lines = String(text || "").trim().split(/\r?\n/)
    for (var i = 0; i < lines.length && out.length < 256; i++) {
      if (lines[i].length > 4096 || lines[i] === "") continue
      var f = lines[i].split("\t")
      if (f.length < 3) continue
      var name = boundedField(f[0], 256)
      if (name === "") continue
      if (profileFilter !== "" && name !== profileFilter) continue
      var state = boundedField(f[1], 64)
      out.push({
        name: name,
        state: state,
        active: state === "active",
        connecting: state === "activating" || state === "deactivating",
        failed: state === "failed",
        enabled: boundedField(f[2], 64) === "enabled",
        loginUrl: state === "activating" ? boundedField(f[3], 1024) : ""
      })
    }
    out.sort(function(a, b) {
      if (a.active !== b.active) return a.active ? -1 : 1
      return String(a.name).localeCompare(String(b.name))
    })
    return out
  }

  function parseDetails(text) {
    var info = ({})
    var lines = String(text || "").trim().split(/\r?\n/)
    for (var i = 0; i < lines.length; i++) {
      var at = lines[i].indexOf("=")
      if (at > 0 && lines[i].length <= 4096) {
        info[boundedField(lines[i].substring(0, at), 64)] =
          boundedField(lines[i].substring(at + 1), 256)
      }
    }
    connectionInfo = info
  }

  function finalizeList() {
    if (listExitCode === null || !listStreamFinished) return
    queryAvailable = listExitCode === 0
    if (listExitCode === 0) {
      profiles = parseProfiles(listOutput)
      // Failures of an action stay until the next action or a manual refresh.
      if (errorFromPoll) setError("")
      openRequestedLogin()
      refreshDetails()
    } else {
      setError(listTimedOut ? "Reading /etc/openfortivpn timed out."
        : listOutput === "" ? "Could not read openfortivpn profiles." : listOutput)
      errorFromPoll = true
    }
  }

  function checkDeps() {
    if (depsHelper === "" || depsCheckProcess.running) return
    depsOutput = ""
    depsCheckProcess.command = [depsHelper, "check"]
    depsCheckProcess.running = true
  }

  function installDeps() {
    if (depsHelper === "" || depsInstallProcess.running) return
    beginWrite()
    depsInstallProcess.command = [depsHelper, "install"]
    depsInstallProcess.running = true
  }

  function parseDeps(text) {
    var info = ({})
    var lines = String(text || "").trim().split(/\r?\n/)
    for (var i = 0; i < lines.length; i++) {
      var at = lines[i].indexOf("=")
      if (at > 0) info[boundedField(lines[i].substring(0, at), 64)] =
        boundedField(lines[i].substring(at + 1), 4096)
    }
    hasOpenfortivpn = info["openfortivpn"] === "yes"
    hasUnit = info["unit"] === "yes"
    depsInstallable = info["installable"] === "yes"
    depsVersion = info["version"] || ""
    helpersState = info["helpers"] === "yes" ? "yes"
      : info["helpers"] === "stale" ? "stale" : "no"
    var setupPath = info["setup"] || ""
    setupCommand = setupPath === "" ? "" : 'sudo "' + setupPath + '" install'
    depsChecked = true
  }

  function resetTraffic() {
    _lastTraffic = null
    rxRate = 0; txRate = 0; rxTotal = 0; txTotal = 0
    rxHistory = []; txHistory = []
  }

  function pushSample(history, value) {
    var out = history.slice(Math.max(0, history.length - trafficSamples + 1))
    out.push(value)
    return out
  }

  function parseTraffic(text, iface) {
    if (iface !== trafficIface) return
    var f = String(text || "").trim().split(/\s+/)
    var rx = parseFloat(f[0]), tx = parseFloat(f[1])
    if (f.length < 2 || !isFinite(rx) || !isFinite(tx)) return
    var now = Date.now()
    var last = _lastTraffic
    _lastTraffic = { rx: rx, tx: tx, at: now }
    rxTotal = rx; txTotal = tx
    if (!last) return
    var dt = (now - last.at) / 1000
    // A counter that went backwards means the link was recreated: restart.
    if (dt <= 0 || rx < last.rx || tx < last.tx) return
    rxRate = (rx - last.rx) / dt
    txRate = (tx - last.tx) / dt
    rxHistory = pushSample(rxHistory, rxRate)
    txHistory = pushSample(txHistory, txRate)
  }

  function formatBytes(bytes, suffix) {
    var units = ["B", "KB", "MB", "GB", "TB"]
    var v = Math.max(0, bytes || 0), i = 0
    while (v >= 1000 && i < units.length - 1) { v /= 1000; i++ }
    return (i === 0 ? Math.round(v) : v.toFixed(v < 10 ? 1 : 0)) + " " + units[i] + (suffix || "")
  }

  function refresh() {
    if (queryHelper === "" || listProcess.running) return
    listOutput = ""
    listTimedOut = false
    listExitCode = null
    listStreamFinished = false
    listProcess.command = [queryHelper, "list"]
    listProcess.running = true
  }

  function refreshDetails() {
    if (connectedCount === 0) { connectionInfo = ({}); return }
    if (detailsProcess.running) return
    detailsProcess.command = [queryHelper, "details"]
    detailsProcess.running = true
  }

  function runUnit(helperPath, action, name) {
    if (name === "" || anyWriteRunning) return
    busyName = name
    beginWrite()
    actionProcess.command = [helperPath, action, name]
    actionProcess.running = true
  }

  function openLogin(url) {
    if (/^https:\/\//.test(url)) Quickshell.execDetached(["omarchy-launch-browser", url])
  }

  function openRequestedLogin() {
    for (var i = 0; i < profiles.length; i++) {
      if (profiles[i].name !== loginRequested || profiles[i].loginUrl === "") continue
      loginRequested = ""
      openLogin(profiles[i].loginUrl)
      return
    }
  }

  function canCancel(profile) {
    if (!profile.connecting || cancelRunning) return false
    return !anyWriteRunning || (actionRunning && busyName === profile.name)
  }

  // Runs alongside a pending start: stopping the unit is what makes the
  // blocked `systemctl start` return.
  function cancelConnection(helperPath, profile) {
    if (!profile || !canCancel(profile)) return
    loginRequested = ""
    setError("")
    muteErrors = true
    cancelProcess.command = [helperPath, "stop", profile.name]
    cancelProcess.running = true
  }

  function toggleConnection(helperPath, profile) {
    if (!profile || profile.connecting || anyWriteRunning) return
    loginRequested = profile.active ? "" : profile.name
    runUnit(helperPath, profile.active ? "stop" : "start", profile.name)
  }

  function toggleAutostart(helperPath, profile) {
    if (!profile || anyWriteRunning) return
    runUnit(helperPath, profile.enabled ? "disable" : "enable", profile.name)
  }

  function beginImport(pickHelper) {
    if (pickRunning || installRunning) return
    setError("")
    pickOutput = ""
    pickProcess.command = [pickHelper]
    pickProcess.running = true
  }

  function cancelImport() {
    pendingImportPath = ""
    pendingImportName = ""
    setError("")
  }

  function confirmImport(installHelper, name) {
    var clean = String(name || "").trim()
    if (pendingImportPath === "" || clean === "" || installRunning) return
    beginWrite()
    installProcess.command = [installHelper, pendingImportPath, clean]
    installProcess.running = true
  }

  function renameProfile(renameHelper, oldName, newName) {
    var clean = String(newName || "").trim()
    if (oldName === "" || clean === "" || clean === oldName || anyWriteRunning) return
    busyName = oldName
    beginWrite()
    renameProcess.command = [renameHelper, oldName, clean]
    renameProcess.running = true
  }

  function beginEdit(editHelper, name) {
    if (name === "" || anyWriteRunning) return
    busyName = name
    beginWrite()
    editValues = ({})
    editSaving = false
    editProcess.received = ({})
    editProcess.cancelled = false
    editProcess.saved = false
    editProcess.stdinEnabled = true
    editProcess.command = [editHelper, name]
    editProcess.running = true
  }

  // Closing stdin without "commit" is how the root helper is told to quit; it
  // runs as root, so it cannot be signalled from here.
  function cancelEdit() {
    editProcess.cancelled = true
    editingName = ""
    editProcess.stdinEnabled = false
  }

  function saveEdit(values) {
    if (!editRunning || editSaving) return
    editSaving = true
    var out = ""
    for (var key in values) out += key + "=" + String(values[key]).replace(/[\r\n]/g, "") + "\n"
    editProcess.write(out + "commit\n")
  }

  function removeProfile(removeHelper, name) {
    if (name === "" || anyWriteRunning) return
    busyName = name
    beginWrite()
    removeProcess.command = [removeHelper, name]
    removeProcess.running = true
  }

  Process {
    id: listProcess
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        service.listOutput = service.boundedText(text, 262144)
        service.listStreamFinished = true
        service.finalizeList()
      }
    }
    stderr: StdioCollector { waitForEnd: true }
    onStarted: listDeadline.restart()
    onExited: function(code) {
      listDeadline.stop()
      listKill.stop()
      service.listExitCode = code
      service.finalizeList()
    }
  }

  Process {
    id: depsCheckProcess
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: service.depsOutput = service.boundedText(text, 8192)
    }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(code) {
      if (code === 0) service.parseDeps(service.depsOutput)
      else service.depsChecked = true
    }
  }

  Process {
    id: depsInstallProcess
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: service.writeError(text) }
    onExited: function(code) {
      service.endWrite(code)
      if (code === 0) service.dependenciesInstalled()
      // Re-check either way: a partial success still changes what is present.
      service.checkDeps()
      refreshDelay.restart()
    }
  }

  Process {
    id: trafficProcess
    property string iface: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: service.parseTraffic(service.boundedText(text, 256), trafficProcess.iface)
    }
    stderr: StdioCollector { waitForEnd: true }
  }

  Process {
    id: detailsProcess
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: service.parseDetails(service.boundedText(text, 65536))
    }
    stderr: StdioCollector { waitForEnd: true }
  }

  Process {
    id: actionProcess
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: service.writeError(text) }
    onExited: function(code) {
      service.busyName = ""
      service.loginRequested = ""
      service.endWrite(code)
      refreshDelay.restart()
    }
  }

  Process {
    id: cancelProcess
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { id: cancelErrors; waitForEnd: true }
    onExited: function(code) {
      if (code !== 0) service.setError(cancelErrors.text || "Could not cancel the connection.")
      refreshDelay.restart()
    }
  }

  Process {
    id: editProcess
    property var received: ({})
    property bool cancelled: false
    property bool saved: false
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) {
        if (line === "ready") {
          if (editProcess.cancelled) return
          service.editValues = editProcess.received
          service.editingName = service.busyName
          service.editReady()
        } else if (line === "saved") {
          editProcess.saved = true
        } else {
          var at = line.indexOf("=")
          if (at > 0) editProcess.received[line.substring(0, at)] = service.boundedField(line.substring(at + 1), 4096)
        }
      }
    }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: service.writeError(text) }
    onExited: function(code) {
      var expired = code === 0 && !editProcess.saved && !editProcess.cancelled
      service.busyName = ""
      service.editingName = ""
      service.editSaving = false
      service.editValues = ({})
      service.endWrite(code)
      if (expired) service.setError("The edit form was open too long and was closed. Nothing was saved.")
      refreshDelay.restart()
    }
  }

  Process {
    id: pickProcess
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: service.pickOutput = service.boundedText(text, 8192)
    }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: service.setError(text) }
    onExited: function(code) {
      // Exit 1 is a dismissed file chooser -- a cancel, not an error.
      if (code === 1) { service.setError(""); return }
      if (code !== 0) return
      var parts = String(service.pickOutput).trim().split("\t")
      if (parts.length < 2 || parts[0] === "") return
      service.pendingImportPath = service.boundedField(parts[0], 4096)
      service.pendingImportName = service.boundedField(parts[1], 256)
      service.importReady(service.pendingImportPath, service.pendingImportName)
    }
  }

  Process {
    id: installProcess
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: service.writeError(text) }
    onExited: function(code) {
      if (code === 0) service.cancelImport()
      service.endWrite(code)
      refreshDelay.restart()
    }
  }

  Process {
    id: renameProcess
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: service.writeError(text) }
    onExited: function(code) {
      service.busyName = ""
      service.endWrite(code)
      refreshDelay.restart()
    }
  }

  Process {
    id: removeProcess
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: service.writeError(text) }
    onExited: function(code) {
      service.busyName = ""
      service.endWrite(code)
      refreshDelay.restart()
    }
  }

  // Packages do not appear and disappear on their own, so this runs once at
  // startup rather than on every poll.
  Component.onCompleted: checkDeps()

  Timer {
    interval: service.refreshInterval
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: service.refresh()
  }
  // A SAML login has a 50 second window, so look for its URL promptly.
  Timer {
    interval: 1000
    running: service.loginRequested !== "" && service.actionRunning
    repeat: true
    onTriggered: service.refresh()
  }
  Timer {
    interval: 1000
    running: service.connectedCount > 0 && service.trafficIface !== ""
    repeat: true
    triggeredOnStart: true
    onRunningChanged: if (!running) service.resetTraffic()
    onTriggered: {
      if (trafficProcess.running) return
      var base = "/sys/class/net/" + service.trafficIface + "/statistics/"
      trafficProcess.iface = service.trafficIface
      trafficProcess.command = ["cat", base + "rx_bytes", base + "tx_bytes"]
      trafficProcess.running = true
    }
  }
  // Settling delay: systemd needs a moment before its state reflects the action.
  Timer { id: refreshDelay; interval: 700; onTriggered: service.refresh() }
  Timer {
    id: listDeadline
    interval: 8000
    onTriggered: {
      if (!listProcess.running) return
      service.listTimedOut = true
      listProcess.signal(15)
      listKill.restart()
    }
  }
  Timer { id: listKill; interval: 1000; onTriggered: if (listProcess.running) listProcess.signal(9) }
}
