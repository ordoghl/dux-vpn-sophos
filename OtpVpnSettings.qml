import QtQuick
import Quickshell.Io
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: settingsRoot
    pluginId: "otpVpn"

    ToggleSetting {
        settingKey: "quickConnect"
        label: "Quick connect"
        description: "With a TOTP secret saved, a click on the bar icon connects right away. Turned off, a click always opens the popout."
        defaultValue: true
    }

    // Not a plugin setting: the value lives in the NetworkManager connection
    // (ipv4/ipv6.never-default), so it is read from and written to there.
    Row {
        id: splitRow
        width: parent.width
        spacing: Theme.spacingM

        readonly property string helper: Qt.resolvedUrl("vpnctl.sh").toString().replace("file://", "")
        property string uuid: ""
        property bool known: false
        property bool splitOn: false
        property bool busy: false
        property string error: ""

        function load() {
            uuid = settingsRoot.loadValue("connectionUuid", "") || "";
            known = false;
            if (!uuid)
                return;
            getProc.command = ["bash", helper, "getsplit", uuid];
            getProc.running = true;
        }

        Component.onCompleted: Qt.callLater(load)

        Process {
            id: getProc
            running: false
            stdout: StdioCollector {
                onStreamFinished: {
                    splitRow.splitOn = text.trim() === "1";
                    splitRow.known = true;
                }
            }
        }

        Process {
            id: setProc
            running: false
            stderr: StdioCollector {
                id: setErr
            }
            onExited: exitCode => {
                splitRow.busy = false;
                if (exitCode !== 0)
                    splitRow.error = (setErr.text || "").trim() || "Could not change the connection";
                splitRow.load();
            }
        }

        Column {
            width: parent.width - toggle.width - Theme.spacingM
            spacing: Theme.spacingXS
            anchors.verticalCenter: parent.verticalCenter

            StyledText {
                text: "Send only company traffic through the VPN"
                font.pixelSize: Theme.fontSizeLarge
                font.weight: Theme.fontWeightMedium
                color: Theme.surfaceText
                width: parent.width
            }

            StyledText {
                text: !splitRow.uuid ? "Pick a connection in the popout first." : "Only the networks the VPN server lists go through the tunnel; everything else uses your normal connection. Turn on when the internet stops working while connected. Takes effect on the next connect."
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
                width: parent.width
                wrapMode: Text.WordWrap
            }

            StyledText {
                visible: splitRow.error !== ""
                text: splitRow.error
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.error
                width: parent.width
                wrapMode: Text.WordWrap
            }
        }

        DToggle {
            id: toggle
            anchors.verticalCenter: parent.verticalCenter
            checked: splitRow.splitOn
            enabled: splitRow.known && !splitRow.busy
            onToggled: isChecked => {
                splitRow.splitOn = isChecked;
                splitRow.busy = true;
                splitRow.error = "";
                setProc.command = ["bash", splitRow.helper, "setsplit", splitRow.uuid, isChecked ? "1" : "0"];
                setProc.running = true;
            }
        }
    }
}
