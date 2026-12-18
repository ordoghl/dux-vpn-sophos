import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Plugins

PluginSettings {
    pluginId: "otpVpn"

    ToggleSetting {
        settingKey: "quickConnect"
        label: "Quick connect"
        description: "With a TOTP secret saved, a click on the bar icon connects right away. Turned off, a click always opens the popout."
        defaultValue: true
    }
}
