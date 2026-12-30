import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// FortiVPN bar widget.
//
// Presented as "FortiVPN" because that is what people are connecting to; the
// tunnelling is done by the openfortivpn package, which is what the paths, unit
// names and the dependency installer all refer to. Unaffiliated with Fortinet.
//
// Profiles are the *.conf files in /etc/openfortivpn; each one is an instance of
// the packaged openfortivpn@.service template. Connecting is therefore just
// `systemctl start openfortivpn@<name>`, which routes authorization through
// polkit -- the shell's own polkit agent renders the prompt. Nothing here is
// setuid and no polkit rule is installed.
Panel {
  id: root
  moduleName: "rhakbari.openfortivpn"
  ipcTarget: "rhakbari.openfortivpn"
  manageIpc: false

  readonly property var profiles: service.profiles
  readonly property string lastError: service.lastError
  readonly property string busyName: service.busyName
  readonly property var connectionInfo: service.connectionInfo
  readonly property int connectedCount: service.connectedCount
  readonly property string activeName: service.activeName
  readonly property string connectingName: service.connectingName
  readonly property bool anyFailed: service.anyFailed

  property string pendingDeleteName: ""
  property string importName: ""
  property string renameOldName: ""
  property string renameName: ""

  // barForeground (inherited from the Panel base) tracks the bar's
  // transparent-background mode and its color-swap animation, same as every
  // default plugin's icon; bar.foreground does neither, which was the bug.
  readonly property color foreground: barForeground
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string profileFilter: String(settings.profile || "").trim()
  readonly property bool showLabel: settings.showLabel === true
  readonly property int refreshInterval: Math.max(2, Math.min(300,
    parseInt(String(settings.refreshIntervalSec || 5), 10) || 5)) * 1000

  // Supplementary-plane Nerd Font glyphs. Each codepoint was checked against
  // the font fontconfig resolves `monospace` to, so none of these render tofu.
  readonly property string iconConnected: "󰦝"      // U+F099D shield-lock
  readonly property string iconDisconnected: "󰦜"   // U+F099C shield-off-outline
  readonly property string iconFailed: "󰀦"         // U+F0026 alert-circle
  readonly property string iconRefresh: "󰑐"        // U+F0450 refresh
  readonly property string iconImport: "󰋺"         // U+F02FA import
  readonly property string iconDelete: "󰆴"         // U+F01B4 delete
  readonly property string iconBoot: "󰚥"           // U+F06A5 power-plug
  readonly property string iconEdit: "󰏫"           // U+F03EB pencil
  readonly property string iconRename: "󰑕"         // U+F0455 rename-box
  readonly property string iconInstall: "󰉆"        // U+F0246 tray-arrow-down

  readonly property bool setupRequired: service.depsChecked && !service.depsOk

  // The privileged helpers live in a root-owned directory that only
  // `sudo ofv-setup install` can populate, so import, rename and delete are
  // unavailable until that has been run. Connect and disconnect still work --
  // those go through systemd, not pkexec.
  readonly property bool helperSetupRequired: service.depsChecked && !service.helpersReady

  readonly property string barIcon: setupRequired ? iconFailed
    : connectedCount > 0 ? iconConnected
    : anyFailed ? iconFailed
    : iconDisconnected
  readonly property color stateColor: connectedCount > 0 ? accent
    : anyFailed ? urgent
    : dim

  readonly property string statusLine: setupRequired ? "Setup required"
    : !service.queryAvailable ? "openfortivpn unavailable"
    : service.loginName !== "" ? "Waiting for sign-in · " + service.loginName
    : connectingName !== "" ? "Connecting · " + connectingName
    : connectedCount > 0 ? "Connected · " + activeName
    : anyFailed ? "Last connection failed"
    : profiles.length > 0 ? "Disconnected"
    : "No profiles installed"

  readonly property string tooltip: setupRequired
    ? "FortiVPN: backend not installed"
    : connectedCount > 0 ? "FortiVPN: " + activeName + " connected"
    : profiles.length > 0 ? "FortiVPN: disconnected" : "FortiVPN: no profiles"

  // Re-checking the dependency state here (not just at startup) is what lets
  // the setup card clear itself once `sudo ofv-setup install` has been run,
  // without restarting the shell.
  function refresh() {
    service.checkDeps()
    service.refresh()
  }

  // Resolve bundled helpers relative to this file so the plugin works from any
  // plugin directory, including paths containing spaces.
  function bundledPath(name) {
    return decodeURIComponent(String(Qt.resolvedUrl(name)).replace(/^file:\/\//, ""))
  }

  function toggleConnection(profile) {
    service.toggleConnection(bundledPath("ofv-unit"), profile)
  }
  function toggleAutostart(profile) {
    service.toggleAutostart(bundledPath("ofv-unit"), profile)
  }
  function beginImport() {
    service.beginImport(bundledPath("ofv-pick"))
  }
  function confirmImport() {
    service.confirmImport(bundledPath("ofv-install"), importName)
  }
  function cancelImport() {
    service.cancelImport()
    importName = ""
  }
  function cancelConnection(profile) {
    service.cancelConnection(bundledPath("ofv-unit"), profile)
  }

  function requestEdit(profile) {
    cancelImport()
    cancelDelete()
    cancelRename()
    service.beginEdit(bundledPath("ofv-edit"), profile.name)
  }
  function saveEdit() {
    if (editProblem !== "" || service.editSaving) return
    service.saveEdit({
      "host": editHost.text.trim(),
      "port": editPort.text.trim(),
      "username": editUser.text.trim(),
      "password": editPassword.text,
      "realm": editRealm.text.trim(),
      "trusted-cert": editCert.text.trim(),
      "saml-login": editSaml ? (service.editValues["saml-login"] || "8020") : ""
    })
  }

  property bool editSaml: false

  // Mirrors the checks in ofv-edit-root, which are the ones that count.
  readonly property string editProblem: {
    if (!/^[A-Za-z0-9.:_-]{1,253}$/.test(editHost.text.trim())) return "Enter the gateway's host name or IP address."
    var port = editPort.text.trim()
    if (port !== "" && (!/^[1-9][0-9]{0,4}$/.test(port) || Number(port) > 65535)) return "The port must be between 1 and 65535."
    if (editCert.text.trim() !== "" && !/^[0-9a-fA-F]{64}(\s+[0-9a-fA-F]{64})*$/.test(editCert.text.trim()))
      return "A trusted certificate is a 64-digit SHA-256 digest."
    var v = service.editValues
    if (!editSaml && editPassword.text === "" && v["has-password"] === "yes"
        && (editHost.text.trim() !== (v["host"] || "") || (port || "443") !== (v["port"] || "443")))
      return "The host or port changed. Enter the password again."
    return ""
  }

  function installDeps() { service.installDeps() }

  function requestRename(profile) {
    cancelImport()
    cancelDelete()
    renameOldName = profile.name
    renameName = profile.name
    service.setError("")
    Qt.callLater(function() { renameField.forceActiveFocus(); renameField.selectAll() })
  }
  function cancelRename() {
    renameOldName = ""
    renameName = ""
  }
  function confirmRename() {
    if (!renameNameValid) return
    service.renameProfile(bundledPath("ofv-rename"), renameOldName, renameName)
    cancelRename()
  }

  function requestDelete(profile) {
    cancelImport()
    cancelRename()
    pendingDeleteName = profile.name
  }
  function cancelDelete() { pendingDeleteName = "" }
  function confirmDelete() {
    if (pendingDeleteName === "") return
    service.removeProfile(bundledPath("ofv-remove"), pendingDeleteName)
    pendingDeleteName = ""
  }

  // A profile name becomes a systemd instance and a filename, so it is held to
  // the same charset the helper scripts validate against.
  readonly property bool importNameValid: /^[A-Za-z0-9._-]+$/.test(importName.trim())
    && importName.trim() !== "." && importName.trim() !== ".."

  // A rename must also not collide with a profile that already exists.
  readonly property bool renameNameValid: {
    var n = renameName.trim()
    if (!/^[A-Za-z0-9._-]+$/.test(n) || n === "." || n === "..") return false
    if (n === renameOldName) return false
    for (var i = 0; i < profiles.length; i++) if (profiles[i].name === n) return false
    return true
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight
  onOpenedChanged: if (opened) { refresh(); Qt.callLater(function() { keys.forceActiveFocus() }) }

  // ShellIpc rather than a plain IpcHandler: every monitor's bar has its own copy
  // of this widget, and only one of them may answer the target.
  Commons.ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { root.refresh(); return "ok" }
    function status(): string { return root.tooltip }
  }

  OfvService {
    id: service
    profileFilter: root.profileFilter
    refreshInterval: root.refreshInterval
    queryHelper: root.bundledPath("ofv-query")
    depsHelper: root.bundledPath("ofv-deps")
    onDependenciesInstalled: root.refresh()
    onEditReady: {
      var v = service.editValues
      editHost.text = v["host"] || ""
      editPort.text = v["port"] || ""
      editUser.text = v["username"] || ""
      editPassword.text = ""
      editRealm.text = v["realm"] || ""
      editCert.text = v["trusted-cert"] || ""
      root.editSaml = (v["saml-login"] || "") !== ""
      // The authorization prompt may have taken focus and closed the panel.
      if (!root.opened) root.open()
      Qt.callLater(function() { editHost.forceActiveFocus() })
    }
    onEditingNameChanged: if (editingName === "") {
      editPassword.text = ""
      if (root.opened) Qt.callLater(function() { keys.forceActiveFocus() })
    }
    onImportReady: function(path, suggestedName) {
      root.importName = suggestedName
      Qt.callLater(function() { importField.forceActiveFocus(); importField.selectAll() })
    }
  }

  TextMetrics {
    id: nameMetrics
    font.family: root.fontFamily
    font.pixelSize: Style.bar.iconFont
    text: button.labelText
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    slotSize: Style.bar.statusSlot
    tooltipText: root.tooltip
    text: root.barIcon
    // A vertical bar is only as wide as an icon, so the name stays in the tooltip.
    labelText: root.showLabel && root.connectedCount > 0 && !vertical ? root.activeName : ""
    // Omarchy 4.5 does not widen the button for its label; 4.6 does. Setting the
    // width here gives both the same result.
    fixedWidth: vertical ? -1
      : slotSize + (labelText === "" ? 0 : Math.ceil(nameMetrics.advanceWidth) + Style.space(6))
    foreground: root.connectedCount > 0 ? root.accent
      : root.anyFailed ? root.urgent
      : Qt.alpha(root.foreground, 0.55)
    onPressed: function(code) { if (code === Qt.LeftButton) root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keys
    contentWidth: panel.fittedContentWidth(Style.space(440))
    contentHeight: panel.fittedContentHeight(service.editingName === "" ? panelContent.implicitHeight
      : Math.max(panelContent.implicitHeight, editColumn.implicitHeight + Style.space(54)), Style.space(820))

    PanelKeyCatcher {
      id: keys
      anchors.fill: parent
      // Modal overlays own the keyboard while they are up.
      blocked: service.pendingImportPath !== "" || root.pendingDeleteName !== ""
        || root.renameOldName !== "" || service.editingName !== ""
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") { service.setError(""); root.refresh() }
        else if (t === "i" || t === "I") { if (!root.helperSetupRequired) root.beginImport() }
      }

      Flickable {
        anchors.fill: parent
        contentWidth: width
        contentHeight: panelContent.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: panelContent
          width: parent.width
          spacing: Style.space(12)

          // ------------------------------------------------------------ hero
          Item {
            width: parent.width
            implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, refreshBtn.height)

            Text {
              textFormat: Text.PlainText
              id: heroIcon
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              text: root.barIcon
              color: root.stateColor
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }

            Column {
              id: heroLabels
              anchors.left: heroIcon.right
              anchors.leftMargin: Style.space(14)
              anchors.right: refreshBtn.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: "FortiVPN"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
                elide: Text.ElideRight
              }
              Text {
                width: parent.width
                text: root.statusLine.toUpperCase()
                textFormat: Text.PlainText
                color: root.connectedCount > 0 ? root.accent : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                font.letterSpacing: 1.2
                elide: Text.ElideRight
              }
            }

            Rectangle {
              id: refreshBtn
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(32)
              height: Style.space(32)
              radius: Style.cornerRadius > 0 ? Style.space(6) : Style.space(3)
              color: refreshMouse.containsMouse
                ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)
                : "transparent"
              border.width: 1
              border.color: root.dim
              Text {
                textFormat: Text.PlainText
                anchors.centerIn: parent
                text: root.iconRefresh
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
              MouseArea {
                id: refreshMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: { service.setError(""); root.refresh() }
              }
            }
          }

          PanelSeparator { width: parent.width; foreground: root.foreground }

          // ----------------------------------------------------------- error
          Rectangle {
            visible: root.lastError !== ""
            width: parent.width
            height: errorText.implicitHeight + Style.space(16)
            radius: Style.cornerRadius > 0 ? Style.space(5) : Style.space(3)
            color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.10)
            border.width: 1
            border.color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.45)

            Text {
              id: errorText
              anchors.centerIn: parent
              width: parent.width - Style.space(18)
              text: root.lastError
              textFormat: Text.PlainText
              color: root.urgent
              wrapMode: Text.Wrap
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          // ------------------------------------------------ setup required
          //
          // Two things can be missing, and they are missing for different
          // reasons. The openfortivpn backend is a package the widget can
          // install for itself. The privileged helpers are not: they have to be
          // copied into a root-owned directory by `sudo ofv-setup install`,
          // run by hand, because a button that installed code destined to run
          // as root out of a directory the user can write is precisely the hole
          // that arrangement exists to close. So when the helpers are absent
          // this card stops offering to do it and shows the command instead.
          Rectangle {
            visible: root.setupRequired || root.helperSetupRequired
            width: parent.width
            implicitHeight: setupColumn.implicitHeight + Style.space(26)
            radius: Style.cornerRadius > 0 ? Style.space(6) : Style.space(3)
            readonly property color tint: root.setupRequired ? root.urgent : root.accent
            color: Qt.rgba(tint.r, tint.g, tint.b, 0.06)
            border.width: 1
            border.color: Qt.rgba(tint.r, tint.g, tint.b, 0.40)

            Column {
              id: setupColumn
              anchors.centerIn: parent
              width: parent.width - Style.space(28)
              spacing: Style.space(9)

              Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: service.helpersState === "stale" && !root.setupRequired
                    ? "FortiVPN needs setup re-run"
                  : root.helperSetupRequired ? "FortiVPN setup not finished"
                  : "FortiVPN backend not installed"
                textFormat: Text.PlainText
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }

              Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: service.helpersState === "stale"
                    ? "The plugin was updated, so the privileged helpers installed on this system no longer match it. Re-run setup in a terminal."
                  : root.helperSetupRequired
                    ? "Run this once in a terminal. It installs the widget's privileged helpers into a root-owned directory, and the openfortivpn backend that carries the tunnel."
                  : service.depsInstallable
                    ? "FortiVPN tunnels are handled by the openfortivpn package and its systemd unit. Install it to get started."
                    : "This widget needs the openfortivpn package. Install it with your distribution's package manager."
                textFormat: Text.PlainText
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              // Selectable, so the command can be copied rather than retyped.
              Rectangle {
                visible: root.helperSetupRequired && service.setupCommand !== ""
                width: parent.width
                implicitHeight: setupCommandText.implicitHeight + Style.space(14)
                radius: Style.cornerRadius > 0 ? Style.space(4) : 0
                color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.07)

                TextEdit {
                  id: setupCommandText
                  anchors.centerIn: parent
                  width: parent.width - Style.space(14)
                  text: service.setupCommand
                  readOnly: true
                  selectByMouse: true
                  wrapMode: TextEdit.Wrap
                  textFormat: TextEdit.PlainText
                  color: root.foreground
                  selectionColor: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.35)
                  selectedTextColor: root.foreground
                  font.family: "monospace"
                  font.pixelSize: Style.font.caption
                }
              }

              Text {
                visible: root.helperSetupRequired && !root.setupRequired
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: "Connecting and disconnecting still work. Importing, editing, renaming and deleting profiles do not."
                textFormat: Text.PlainText
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              OfvActionButton {
                visible: !root.helperSetupRequired && service.depsInstallable
                width: parent.width
                foreground: root.foreground
                dim: root.dim
                fontFamily: root.fontFamily
                iconText: root.iconInstall
                label: service.depsInstalling ? "Installing…" : "Install openfortivpn"
                enabled: !service.depsInstalling
                onActivated: root.installDeps()
              }
            }
          }

          // ------------------------------------------------ live tunnel info
          Column {
            visible: !root.setupRequired && root.connectedCount > 0
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader { text: "TUNNEL"; foreground: root.foreground; fontFamily: root.fontFamily }

            OfvInfoRow {
              foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
              label: "Interface"; value: root.connectionInfo["interface"] || "—"
            }
            OfvInfoRow {
              foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
              label: "Address"; value: root.connectionInfo["address"] || "—"
            }
            OfvInfoRow {
              foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
              label: "Gateway"; value: root.connectionInfo["gateway"] || "—"
            }
            OfvInfoRow {
              foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
              label: "DNS"; value: root.connectionInfo["dns"] || "—"
            }

            OfvTrafficGraph {
              foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
              lineColor: root.accent
              label: "Receiving"
              rateText: service.formatBytes(service.rxRate, "/s") + "  ·  " + service.formatBytes(service.rxTotal)
              history: service.rxHistory
              samples: service.trafficSamples
            }
            OfvTrafficGraph {
              foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
              lineColor: root.foreground
              label: "Transmitting"
              rateText: service.formatBytes(service.txRate, "/s") + "  ·  " + service.formatBytes(service.txTotal)
              history: service.txHistory
              samples: service.trafficSamples
            }

            Item { width: 1; height: Style.space(2) }
            PanelSeparator { width: parent.width; foreground: root.foreground }
          }

          // -------------------------------------------------------- profiles
          PanelSectionHeader {
            visible: !root.setupRequired && root.profiles.length > 0
            text: "PROFILES"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Repeater {
            model: root.setupRequired ? [] : root.profiles

            delegate: Rectangle {
              id: card
              required property var modelData
              readonly property var profile: modelData
              readonly property bool busy: root.busyName === profile.name

              width: panelContent.width
              implicitHeight: cardRow.implicitHeight + Style.space(18)
              radius: Style.cornerRadius > 0 ? Style.space(6) : Style.space(3)
              color: profile.active
                ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.07)
                : cardMouse.containsMouse
                  ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05)
                  : "transparent"
              border.width: 1
              border.color: profile.active
                ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.45)
                : profile.failed
                  ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.40)
                  : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.14)
              opacity: card.busy ? 0.55 : 1

              Behavior on color { ColorAnimation { duration: Style.duration(110) } }
              Behavior on opacity { NumberAnimation { duration: Style.duration(110) } }

              MouseArea { id: cardMouse; anchors.fill: parent; hoverEnabled: true }

              RowLayout {
                id: cardRow
                anchors.fill: parent
                anchors.leftMargin: Style.space(12)
                anchors.rightMargin: Style.space(12)
                anchors.topMargin: Style.space(9)
                anchors.bottomMargin: Style.space(9)
                spacing: Style.space(10)

                // Status dot -- the fastest read of state in the whole panel.
                Rectangle {
                  Layout.alignment: Qt.AlignVCenter
                  implicitWidth: Style.space(8)
                  implicitHeight: Style.space(8)
                  radius: width / 2
                  color: profile.active ? root.accent
                    : profile.failed ? root.urgent
                    : profile.connecting ? root.foreground
                    : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.28)

                  SequentialAnimation on opacity {
                    running: profile.connecting && !Style.reduceMotion
                    alwaysRunToEnd: true
                    loops: Animation.Infinite
                    NumberAnimation { from: 1.0; to: 0.25; duration: 620 }
                    NumberAnimation { from: 0.25; to: 1.0; duration: 620 }
                  }
                }

                ColumnLayout {
                  Layout.fillWidth: true
                  spacing: 0

                  Text {
                    Layout.fillWidth: true
                    text: profile.name
                    textFormat: Text.PlainText
                    color: root.foreground
                    elide: Text.ElideRight
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: profile.active
                  }
                  Text {
                    Layout.fillWidth: true
                    text: {
                      if (profile.active) return "Connected" + (profile.enabled ? " · starts at boot" : "")
                      if (profile.loginUrl !== "") return "Waiting for sign-in"
                      if (profile.connecting) return "Working…"
                      if (profile.failed) return "Failed"
                      return profile.enabled ? "Disconnected · starts at boot" : "Disconnected"
                    }
                    textFormat: Text.PlainText
                    color: profile.failed ? root.urgent : root.dim
                    elide: Text.ElideRight
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }

                OfvPill {
                  visible: profile.loginUrl !== ""
                  Layout.alignment: Qt.AlignVCenter
                  foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                  accentColor: root.accent; urgentColor: root.urgent
                  label: "Sign in"
                  tone: "accent"
                  filled: true
                  onActivated: service.openLogin(profile.loginUrl)
                }

                OfvPill {
                  Layout.alignment: Qt.AlignVCenter
                  foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                  accentColor: root.accent; urgentColor: root.urgent
                  label: profile.active ? "Disconnect" : (profile.connecting ? "Cancel" : "Connect")
                  tone: profile.active || profile.connecting ? "normal" : "accent"
                  filled: !profile.active && !profile.connecting
                  enabled: profile.connecting ? service.canCancel(profile) : !service.anyWriteRunning
                  onActivated: profile.connecting ? root.cancelConnection(profile) : root.toggleConnection(profile)
                }

                OfvPill {
                  visible: !profile.connecting
                  Layout.alignment: Qt.AlignVCenter
                  foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                  accentColor: root.accent; urgentColor: root.urgent
                  label: root.iconBoot
                  tone: profile.enabled ? "accent" : "normal"
                  enabled: !service.anyWriteRunning
                  onActivated: root.toggleAutostart(profile)
                }

                OfvPill {
                  visible: !profile.connecting
                  Layout.alignment: Qt.AlignVCenter
                  foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                  accentColor: root.accent; urgentColor: root.urgent
                  label: root.iconEdit
                  enabled: !service.anyWriteRunning && !root.helperSetupRequired
                  onActivated: root.requestEdit(profile)
                }

                OfvPill {
                  visible: !profile.connecting
                  Layout.alignment: Qt.AlignVCenter
                  foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                  accentColor: root.accent; urgentColor: root.urgent
                  label: root.iconRename
                  enabled: !service.anyWriteRunning && !root.helperSetupRequired
                  onActivated: root.requestRename(profile)
                }

                OfvPill {
                  visible: !profile.connecting
                  Layout.alignment: Qt.AlignVCenter
                  foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                  accentColor: root.accent; urgentColor: root.urgent
                  label: root.iconDelete
                  tone: "urgent"
                  enabled: !service.anyWriteRunning && !root.helperSetupRequired
                  onActivated: root.requestDelete(profile)
                }
              }
            }
          }

          // ----------------------------------------------------- empty state
          Rectangle {
            visible: !root.setupRequired && root.profiles.length === 0
            width: parent.width
            implicitHeight: emptyColumn.implicitHeight + Style.space(28)
            radius: Style.cornerRadius > 0 ? Style.space(6) : Style.space(3)
            color: "transparent"
            border.width: 1
            border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.14)

            Column {
              id: emptyColumn
              anchors.centerIn: parent
              width: parent.width - Style.space(32)
              spacing: Style.space(6)

              Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: root.profileFilter !== ""
                  ? "No profile named “" + root.profileFilter + "”"
                  : "No profiles yet"
                textFormat: Text.PlainText
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
              Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: "Import the FortiVPN .conf your admin gave you. It is stored in /etc/openfortivpn, readable only by root."
                textFormat: Text.PlainText
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }

          OfvActionButton {
            visible: !root.setupRequired
            width: parent.width
            foreground: root.foreground
            dim: root.dim
            fontFamily: root.fontFamily
            iconText: root.iconImport
            label: service.pickRunning ? "Choose a file…"
              : service.installRunning ? "Installing…"
              : root.helperSetupRequired ? "Import needs setup"
              : "Import profile"
            enabled: !service.pickRunning && !service.installRunning
              && !root.helperSetupRequired
            onActivated: root.beginImport()
          }
        }
      }

      // ------------------------------------------------- import name overlay
      Rectangle {
        visible: service.pendingImportPath !== ""
        anchors.fill: parent
        z: 10
        color: Qt.rgba(0, 0, 0, 0.62)

        MouseArea { anchors.fill: parent }

        Rectangle {
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(24), Style.space(340))
          height: importColumn.implicitHeight + Style.space(30)
          radius: Style.cornerRadius > 0 ? Style.space(8) : Style.space(3)
          color: Commons.Color.popups.background
          border.width: 1
          border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.22)

          Column {
            id: importColumn
            anchors.centerIn: parent
            width: parent.width - Style.space(30)
            spacing: Style.space(11)

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: "Name this profile"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
            }
            Text {
              width: parent.width
              text: "Becomes /etc/openfortivpn/" + (root.importName.trim() || "…") + ".conf "
                + "and the systemd unit openfortivpn@" + (root.importName.trim() || "…") + "."
              textFormat: Text.PlainText
              color: root.dim
              wrapMode: Text.WordWrap
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            TextField {
              id: importField
              width: parent.width
              placeholderText: "Profile name"
              text: root.importName
              foreground: root.foreground
              accent: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              onTextChanged: root.importName = text
              Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Escape) { root.cancelImport(); event.accepted = true }
                else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                  if (root.importNameValid) root.confirmImport()
                  event.accepted = true
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: root.importName !== "" && !root.importNameValid
              width: parent.width
              text: "Use letters, digits, dot, dash or underscore only."
              color: root.urgent
              wrapMode: Text.WordWrap
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Text {
              visible: root.lastError !== ""
              width: parent.width
              text: root.lastError
              textFormat: Text.PlainText
              color: root.urgent
              wrapMode: Text.WordWrap
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Row {
              anchors.right: parent.right
              spacing: Style.space(8)
              OfvPill {
                foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                accentColor: root.accent; urgentColor: root.urgent
                label: "Cancel"
                onActivated: root.cancelImport()
              }
              OfvPill {
                foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                accentColor: root.accent; urgentColor: root.urgent
                label: service.installRunning ? "Installing…" : "Install"
                tone: "accent"
                filled: true
                enabled: root.importNameValid && !service.installRunning
                onActivated: root.confirmImport()
              }
            }
          }
        }
      }

      // ------------------------------------------------------ rename overlay
      Rectangle {
        visible: root.renameOldName !== ""
        anchors.fill: parent
        z: 10
        color: Qt.rgba(0, 0, 0, 0.62)

        MouseArea { anchors.fill: parent }

        Rectangle {
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(24), Style.space(340))
          height: renameColumn.implicitHeight + Style.space(30)
          radius: Style.cornerRadius > 0 ? Style.space(8) : Style.space(3)
          color: Commons.Color.popups.background
          border.width: 1
          border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.22)

          Column {
            id: renameColumn
            anchors.centerIn: parent
            width: parent.width - Style.space(30)
            spacing: Style.space(11)

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: "Rename profile"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
            }
            Text {
              width: parent.width
              text: "Renames the config to /etc/openfortivpn/"
                + (root.renameName.trim() || "…") + ".conf. The tunnel is briefly "
                + "dropped and reconnected if it is up, and a start-at-boot setting "
                + "is carried over."
              textFormat: Text.PlainText
              color: root.dim
              wrapMode: Text.WordWrap
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            TextField {
              id: renameField
              width: parent.width
              placeholderText: "Profile name"
              text: root.renameName
              foreground: root.foreground
              accent: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              onTextChanged: root.renameName = text
              Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Escape) { root.cancelRename(); event.accepted = true }
                else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                  if (root.renameNameValid) root.confirmRename()
                  event.accepted = true
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: root.renameName.trim() !== "" && !root.renameNameValid
                && root.renameName.trim() !== root.renameOldName
              width: parent.width
              text: /^[A-Za-z0-9._-]+$/.test(root.renameName.trim())
                ? "A profile with that name already exists."
                : "Use letters, digits, dot, dash or underscore only."
              color: root.urgent
              wrapMode: Text.WordWrap
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Text {
              visible: root.lastError !== ""
              width: parent.width
              text: root.lastError
              textFormat: Text.PlainText
              color: root.urgent
              wrapMode: Text.WordWrap
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Row {
              anchors.right: parent.right
              spacing: Style.space(8)
              OfvPill {
                foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                accentColor: root.accent; urgentColor: root.urgent
                label: "Cancel"
                onActivated: root.cancelRename()
              }
              OfvPill {
                foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                accentColor: root.accent; urgentColor: root.urgent
                label: service.renameRunning ? "Renaming…" : "Rename"
                tone: "accent"
                filled: true
                enabled: root.renameNameValid && !service.anyWriteRunning
                onActivated: root.confirmRename()
              }
            }
          }
        }
      }

      // -------------------------------------------------------- edit overlay
      Rectangle {
        visible: service.editingName !== ""
        anchors.fill: parent
        z: 10
        color: Qt.rgba(0, 0, 0, 0.62)

        MouseArea { anchors.fill: parent }

        Rectangle {
          anchors.centerIn: parent
          width: parent.width - Style.space(24)
          height: Math.min(parent.height, editColumn.implicitHeight + Style.space(30))
          radius: Style.cornerRadius > 0 ? Style.space(8) : Style.space(3)
          color: Commons.Color.popups.background
          border.width: 1
          border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.22)

          Flickable {
            anchors.fill: parent
            anchors.margins: Style.space(15)
            contentWidth: width
            contentHeight: editColumn.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

          Column {
            id: editColumn
            width: parent.width
            spacing: Style.space(9)

            Text {
              width: parent.width
              text: "Edit " + service.editingName
              textFormat: Text.PlainText
              color: root.foreground
              elide: Text.ElideRight
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
            }

            OfvField {
              id: editHost
              label: "Host"
              width: parent.width
              foreground: root.foreground; dim: root.dim; accent: root.accent; fontFamily: root.fontFamily
              onSubmitted: root.saveEdit()
              onCancelled: service.cancelEdit()
            }

            OfvField {
              id: editPort
              label: "Port"
              placeholder: "443"
              width: parent.width
              foreground: root.foreground; dim: root.dim; accent: root.accent; fontFamily: root.fontFamily
              onSubmitted: root.saveEdit()
              onCancelled: service.cancelEdit()
            }

            Toggle {
              width: parent.width
              label: "SAML sign-in"
              description: "Log in through the browser instead of a stored password"
              checked: root.editSaml
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              onClicked: root.editSaml = !root.editSaml
            }

            OfvField {
              id: editUser
              label: "Username"
              visible: !root.editSaml
              width: parent.width
              foreground: root.foreground; dim: root.dim; accent: root.accent; fontFamily: root.fontFamily
              onSubmitted: root.saveEdit()
              onCancelled: service.cancelEdit()
            }

            OfvField {
              id: editPassword
              label: "Password"
              visible: !root.editSaml
              password: true
              placeholder: service.editValues["has-password"] === "yes" ? "Leave empty to keep it (same host and port)" : ""
              width: parent.width
              foreground: root.foreground; dim: root.dim; accent: root.accent; fontFamily: root.fontFamily
              onSubmitted: root.saveEdit()
              onCancelled: service.cancelEdit()
            }

            OfvField {
              id: editRealm
              label: "Realm (optional)"
              width: parent.width
              foreground: root.foreground; dim: root.dim; accent: root.accent; fontFamily: root.fontFamily
              onSubmitted: root.saveEdit()
              onCancelled: service.cancelEdit()
            }

            OfvField {
              id: editCert
              label: "Trusted certificate (SHA-256, optional)"
              width: parent.width
              foreground: root.foreground; dim: root.dim; accent: root.accent; fontFamily: root.fontFamily
              onSubmitted: root.saveEdit()
              onCancelled: service.cancelEdit()
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: root.editProblem !== "" ? root.editProblem : "Changes apply the next time this profile connects."
              color: root.editProblem !== "" ? root.urgent : root.dim
              wrapMode: Text.WordWrap
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Row {
              anchors.right: parent.right
              spacing: Style.space(8)
              OfvPill {
                foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                accentColor: root.accent; urgentColor: root.urgent
                label: "Cancel"
                enabled: !service.editSaving
                onActivated: service.cancelEdit()
              }
              OfvPill {
                foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                accentColor: root.accent; urgentColor: root.urgent
                label: service.editSaving ? "Saving…" : "Save"
                tone: "accent"
                filled: true
                enabled: root.editProblem === "" && !service.editSaving
                onActivated: root.saveEdit()
              }
            }
          }
          }
        }
      }

      // ------------------------------------------------ delete confirm overlay
      Rectangle {
        visible: root.pendingDeleteName !== ""
        anchors.fill: parent
        z: 10
        color: Qt.rgba(0, 0, 0, 0.62)

        MouseArea { anchors.fill: parent }

        Rectangle {
          anchors.centerIn: parent
          width: Math.min(parent.width - Style.space(24), Style.space(320))
          height: deleteColumn.implicitHeight + Style.space(30)
          radius: Style.cornerRadius > 0 ? Style.space(8) : Style.space(3)
          color: Commons.Color.popups.background
          border.width: 1
          border.color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.45)

          Column {
            id: deleteColumn
            anchors.centerIn: parent
            width: parent.width - Style.space(30)
            spacing: Style.space(11)

            Text {
              width: parent.width
              text: "Delete “" + root.pendingDeleteName + "”?"
              textFormat: Text.PlainText
              color: root.foreground
              elide: Text.ElideRight
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
            }
            Text {
              width: parent.width
              text: "Disconnects the tunnel, clears its boot setting, and removes the config from /etc/openfortivpn. This cannot be undone."
              textFormat: Text.PlainText
              color: root.dim
              wrapMode: Text.WordWrap
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Row {
              anchors.right: parent.right
              spacing: Style.space(8)
              OfvPill {
                foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                accentColor: root.accent; urgentColor: root.urgent
                label: "Cancel"
                onActivated: root.cancelDelete()
              }
              OfvPill {
                foreground: root.foreground; dim: root.dim; fontFamily: root.fontFamily
                accentColor: root.accent; urgentColor: root.urgent
                label: "Delete"
                tone: "urgent"
                filled: true
                enabled: !service.anyWriteRunning
                onActivated: root.confirmDelete()
              }
            }
          }
        }
      }
    }
  }
}
