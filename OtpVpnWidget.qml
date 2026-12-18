import QtQuick
import Quickshell
import Quickshell.Io

import qs.Common
import qs.Services
import qs.DCommon.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    readonly property string helper: Qt.resolvedUrl("vpnctl.sh").toString().replace("file://", "")

    // Saved selection. Everything else about the connection lives in NetworkManager;
    // the password lives in the keyring (Secret Service), never in plugin settings.
    property string connUuid: pluginData.connectionUuid || ""

    property var connections: []          // [{uuid, name}]
    property string vpnState: "disconnected"
    property string connName: ""
    property string userName: ""
    property string remote: ""
    property string ipAddress: ""
    property bool hasPassword: false
    property bool hasTotp: false

    property bool busy: false
    property string busyText: ""
    property string errorText: ""
    property bool editing: false
    property bool popoutOpen: false

    readonly property bool configured: connUuid !== "" && hasPassword
    readonly property bool connected: vpnState === "activated"
    readonly property bool transitioning: busy || vpnState === "activating" || vpnState === "deactivating"
    // Nothing to ask for: a click on the bar icon connects without the popout.
    readonly property bool quickConnectEnabled: pluginData.quickConnect !== false
    readonly property bool quickConnectReady: quickConnectEnabled && configured && hasTotp && !connected && !transitioning

    readonly property string stateLabel: {
        if (busy && busyText)
            return busyText;
        switch (vpnState) {
        case "activated":
            return "Connected";
        case "activating":
            return "Connecting…";
        case "deactivating":
            return "Disconnecting…";
        default:
            return "Disconnected";
        }
    }

    readonly property color stateColor: connected ? Theme.primary : transitioning ? Theme.warning : Theme.surfaceVariantText
    readonly property string stateIcon: connected ? "vpn_lock" : transitioning ? "sync" : "vpn_key_off"

    onConnUuidChanged: refresh()

    Component.onCompleted: {
        listProc.running = true;
        refresh();
    }

    // ---- status ---------------------------------------------------------------

    function refresh() {
        if (!connUuid) {
            vpnState = "disconnected";
            connName = "";
            userName = "";
            remote = "";
            ipAddress = "";
            hasPassword = false;
            hasTotp = false;
            return;
        }
        if (infoProc.running) {
            infoProc.again = true;
            return;
        }
        infoProc.command = ["bash", helper, "info", connUuid];
        infoProc.running = true;
    }

    Process {
        id: infoProc
        property bool again: false
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                const f = text.replace(/\n$/, "").split("\t");
                if (f.length < 7)
                    return;
                root.vpnState = f[0] || "disconnected";
                root.connName = f[1];
                root.userName = f[2];
                root.remote = f[3];
                root.ipAddress = f[4];
                root.hasPassword = f[5] === "1";
                root.hasTotp = f[6] === "1";
            }
        }
        onExited: exitCode => {
            if (exitCode !== 0)
                root.vpnState = "disconnected";
            if (again) {
                again = false;
                root.refresh();
            }
        }
    }

    Process {
        id: listProc
        command: ["bash", root.helper, "list"]
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                const out = [];
                for (const line of text.split("\n")) {
                    const f = line.split("\t");
                    if (f.length >= 2 && f[0])
                        out.push({
                            "uuid": f[0],
                            "name": f[1]
                        });
                }
                root.connections = out;
                // One VPN and nothing chosen yet: take it.
                if (!root.connUuid && out.length === 1)
                    root.selectConnection(out[0].uuid);
            }
        }
    }

    // NetworkManager tells us about every change; refresh shortly after the burst.
    Process {
        id: monitorProc
        command: ["nmcli", "monitor"]
        running: true
        stdout: SplitParser {
            onRead: _ => refreshDebounce.restart()
        }
        onExited: monitorRestart.start()
    }

    Timer {
        id: monitorRestart
        interval: 5000
        onTriggered: monitorProc.running = true
    }

    Timer {
        id: refreshDebounce
        interval: 300
        onTriggered: root.refresh()
    }

    // Fallback in case the monitor misses something (and to pick up the IP).
    Timer {
        interval: root.popoutOpen ? 3000 : 20000
        running: true
        repeat: true
        onTriggered: root.refresh()
    }

    // ---- actions (one at a time, queued) ---------------------------------------

    property var _queue: []

    function run(args, input, label, onDone) {
        _queue.push({
            "args": args,
            "input": input,
            "label": label,
            "onDone": onDone
        });
        _next();
    }

    function _next() {
        if (actionProc.running || _queue.length === 0)
            return;
        const job = _queue.shift();
        actionProc.job = job;
        actionProc.command = ["bash", helper].concat(job.args);
        busy = true;
        busyText = job.label || "";
        errorText = "";
        actionProc.running = true;
    }

    Process {
        id: actionProc
        property var job: null
        running: false
        stdinEnabled: true
        stdout: StdioCollector {}
        stderr: StdioCollector {
            id: actionErr
        }
        onStarted: write((job && job.input ? job.input : "") + "\n")
        onExited: exitCode => {
            const job = actionProc.job;
            const err = (actionErr.text || "").trim();
            root.busy = false;
            root.busyText = "";
            if (exitCode !== 0) {
                root.errorText = err || ("Failed (exit " + exitCode + ")");
                root._queue = [];
                // Started from the bar icon: nobody is looking at the popout.
                if (!root.popoutOpen)
                    ToastService.showError(job && job.args[0] === "connect" ? "VPN connection failed" : "VPN action failed", root.errorText);
            } else if (job && job.onDone) {
                job.onDone();
            }
            root.refresh();
            Qt.callLater(root._next);
        }
    }

    function selectConnection(uuid) {
        if (pluginService)
            pluginService.savePluginData(pluginId, "connectionUuid", uuid);
        connUuid = uuid;
    }

    function connectVpn(code) {
        // Empty code: the helper generates it from the saved TOTP secret.
        const otp = (code || "").replace(/\s/g, "");
        if (!otp && !hasTotp) {
            errorText = "Enter the 2FA code";
            return;
        }
        run(["connect", connUuid], otp, "Connecting…", () => ToastService.showInfo("VPN connected", connName));
    }

    function disconnectVpn() {
        run(["disconnect", connUuid], "", "Disconnecting…", null);
    }

    function saveEdit(uuid, user, password, totpSecret) {
        if (!uuid) {
            errorText = "Pick a connection";
            return;
        }
        if (uuid !== connUuid)
            selectConnection(uuid);
        if (user && user !== userName)
            run(["setuser", uuid, user], "", "Saving…", null);
        if (password)
            run(["setpass", uuid], password, "Saving…", null);
        if (totpSecret)
            run(["settotp", uuid], totpSecret, "Saving…", null);
        run(["info", uuid], "", "Saving…", () => {
            root.editing = false;
        });
    }

    function forgetPassword() {
        run(["setpass", connUuid], "", "Saving…", null);
    }

    function forgetTotp() {
        run(["settotp", connUuid], "", "Saving…", null);
    }

    function openEditor() {
        run(["editor", connUuid], "", "", null);
    }

    // ---- bar pill --------------------------------------------------------------

    // DMS reads pillClickAction at click time: a function replaces the popout,
    // null keeps it. Right click sets _forcePopout so the popout still opens.
    property bool _forcePopout: false
    pillClickAction: quickConnectReady && !_forcePopout ? (() => root.connectVpn("")) : null
    pillRightClickAction: () => {
        root._forcePopout = true;
        root.triggerPopout();
        root._forcePopout = false;
    }

    horizontalBarPill: Component {
        Row {
            spacing: Theme.spacingXS

            DIcon {
                name: root.stateIcon
                size: root.iconSize
                color: root.stateColor
                anchors.verticalCenter: parent.verticalCenter
            }

            StyledText {
                visible: root.connected
                text: "VPN"
                font.pixelSize: root.textSize
                color: root.stateColor
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    verticalBarPill: Component {
        DIcon {
            name: root.stateIcon
            size: root.iconSize
            color: root.stateColor
        }
    }

    // ---- popout ----------------------------------------------------------------

    popoutWidth: 380

    popoutContent: Component {
        PopoutComponent {
            id: popout

            headerText: "VPN"
            detailsText: root.connName ? (root.remote ? root.connName + "  ·  " + root.remote : root.connName) : "No connection selected"

            headerActions: Component {
                DActionButton {
                    iconName: root.editing ? "close" : "edit"
                    tooltipText: root.editing ? "Cancel" : "Edit"
                    enabled: !root.busy
                    onClicked: root.editing = !root.editing
                }
            }

            Binding {
                target: root
                property: "popoutOpen"
                value: popout.parentPopout ? popout.parentPopout.shouldBeVisible : false
            }

            Connections {
                target: root
                function onPopoutOpenChanged() {
                    if (root.popoutOpen) {
                        root.errorText = "";
                        listProc.running = true;
                        root.refresh();
                        if (!root.configured)
                            root.editing = true;
                        Qt.callLater(() => {
                            if (otpField.visible)
                                otpField.forceActiveFocus();
                        });
                    }
                }
            }

            Column {
                width: parent.width
                spacing: Theme.spacingM
                topPadding: Theme.spacingS
                bottomPadding: Theme.spacingS

                // -- state card
                Rectangle {
                    width: parent.width
                    height: stateRow.implicitHeight + Theme.spacingM * 2
                    radius: Theme.cornerRadius
                    color: Theme.surfaceContainerHigh

                    Row {
                        id: stateRow
                        x: Theme.spacingM
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - Theme.spacingM * 2
                        spacing: Theme.spacingM

                        DIcon {
                            name: root.stateIcon
                            size: 32
                            color: root.stateColor
                            filled: root.connected
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 32 - Theme.spacingM
                            spacing: 2

                            StyledText {
                                text: root.stateLabel
                                font.pixelSize: Theme.fontSizeLarge
                                color: Theme.surfaceText
                            }

                            StyledText {
                                width: parent.width
                                visible: text.length > 0
                                text: {
                                    const parts = [];
                                    if (root.userName)
                                        parts.push(root.userName);
                                    if (root.connected && root.ipAddress)
                                        parts.push(root.ipAddress);
                                    return parts.join("  ·  ");
                                }
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceVariantText
                                elide: Text.ElideRight
                            }
                        }
                    }
                }

                // -- connect (2FA code)
                Column {
                    width: parent.width
                    spacing: Theme.spacingS
                    visible: !root.editing && !root.connected && root.configured

                    DTextField {
                        id: otpField
                        width: parent.width
                        labelText: root.hasTotp ? "2FA code (optional)" : "2FA code"
                        placeholderText: root.hasTotp ? "Empty: generate from saved TOTP secret" : "123456"
                        hidePlaceholderOnFocus: false
                        leftIconName: "pin"
                        enabled: !root.transitioning
                        onAccepted: {
                            root.connectVpn(text);
                            text = "";
                        }
                    }

                    DButton {
                        width: parent.width
                        text: "Connect"
                        iconName: "vpn_lock"
                        busy: root.busy
                        enabled: !root.transitioning && (root.hasTotp || otpField.text.length > 0)
                        onClicked: {
                            root.connectVpn(otpField.text);
                            otpField.text = "";
                        }
                    }
                }

                StyledText {
                    width: parent.width
                    visible: !root.editing && !root.configured && !root.connected
                    text: "Save your password with the edit button first."
                    wrapMode: Text.WordWrap
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                }

                // -- disconnect
                DButton {
                    width: parent.width
                    visible: !root.editing && (root.connected || root.vpnState === "activating")
                    text: root.connected ? "Disconnect" : "Cancel"
                    iconName: "link_off"
                    variant: "tonal"
                    danger: true
                    busy: root.busy
                    enabled: !root.busy
                    onClicked: root.disconnectVpn()
                }

                // -- edit
                Column {
                    id: editPanel
                    width: parent.width
                    spacing: Theme.spacingS
                    visible: root.editing

                    property string pickedUuid: root.connUuid

                    onVisibleChanged: {
                        if (visible) {
                            pickedUuid = root.connUuid;
                            userField.text = root.userName;
                            passField.text = "";
                            totpField.text = "";
                        }
                    }

                    DDropdown {
                        width: parent.width
                        text: "Connection"
                        options: root.connections.map(c => c.name)
                        optionValues: root.connections.map(c => c.uuid)
                        currentValue: editPanel.pickedUuid
                        emptyText: "No VPN connections in NetworkManager"
                        onValueChanged: value => editPanel.pickedUuid = value
                    }

                    DTextField {
                        id: userField
                        width: parent.width
                        labelText: "Username"
                        leftIconName: "person"
                        enabled: !root.busy
                    }

                    DTextField {
                        id: passField
                        width: parent.width
                        labelText: "Password (without 2FA code)"
                        placeholderText: root.hasPassword ? "Saved, leave empty to keep" : "Not saved yet"
                        leftIconName: "key"
                        echoMode: TextInput.Password
                        showPasswordToggle: true
                        enabled: !root.busy
                        onAccepted: saveButton.clicked()
                    }

                    DTextField {
                        id: totpField
                        width: parent.width
                        labelText: "TOTP secret (optional)"
                        placeholderText: root.hasTotp ? "Saved, leave empty to keep" : "Base32 secret or otpauth:// link"
                        leftIconName: "qr_code_2"
                        echoMode: TextInput.Password
                        showPasswordToggle: true
                        enabled: !root.busy
                        onAccepted: saveButton.clicked()
                    }

                    StyledText {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: "Password and TOTP secret go to your keyring. Server, certificates and the rest stay in NetworkManager. With a TOTP secret saved, the code is generated for you."
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }

                    Row {
                        width: parent.width
                        spacing: Theme.spacingS

                        DButton {
                            id: saveButton
                            text: "Save"
                            iconName: "save"
                            busy: root.busy
                            enabled: !root.busy && editPanel.pickedUuid !== ""
                            onClicked: root.saveEdit(editPanel.pickedUuid, userField.text.trim(), passField.text, totpField.text.trim())
                        }

                        DButton {
                            text: "Advanced"
                            iconName: "tune"
                            variant: "tonal"
                            tooltipText: "Open nm-connection-editor"
                            enabled: !root.busy && root.connUuid !== ""
                            onClicked: root.openEditor()
                        }

                    }

                    Row {
                        width: parent.width
                        spacing: Theme.spacingS
                        visible: root.hasPassword || root.hasTotp

                        DButton {
                            text: "Forget password"
                            iconName: "key_off"
                            variant: "text"
                            danger: true
                            visible: root.hasPassword
                            enabled: !root.busy
                            tooltipText: "Delete saved password from keyring"
                            onClicked: root.forgetPassword()
                        }

                        DButton {
                            text: "Forget TOTP"
                            iconName: "delete"
                            variant: "text"
                            danger: true
                            visible: root.hasTotp
                            enabled: !root.busy
                            tooltipText: "Delete saved TOTP secret from keyring; you type the code again"
                            onClicked: root.forgetTotp()
                        }
                    }
                }

                // -- error
                StyledText {
                    width: parent.width
                    visible: root.errorText.length > 0
                    text: root.errorText
                    wrapMode: Text.WordWrap
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.error
                }
            }
        }
    }
}
