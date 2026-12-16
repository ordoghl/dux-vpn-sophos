# OTP VPN

A [DankMaterialShell](https://github.com/AvengeMedia/DankMaterialShell) bar widget for VPNs that want the 2FA code typed straight after the password, in the same password field. Sophos SSL VPN works this way, and so do some other OpenVPN setups with one-time passwords.

NetworkManager can store the password, but then the code is missing; it can ask every time, but then you type the whole password with each login. This plugin keeps the password in your keyring and asks only for the code. When you connect, it sends `password + code` to NetworkManager as the password.

The popout shows the connection state, username and VPN IP address, and has buttons to connect, disconnect and edit the saved settings.

![The popout: connect view on the left, edit view on the right](docs/screenshot.png)

## Requirements

- DankMaterialShell 2.1 or newer (tested on 2.1.2 with Quickshell 0.3.2 on niri)
- NetworkManager with a VPN connection that already works when you type `password+code` by hand
- `secret-tool` from libsecret
- A Secret Service keyring that is unlocked at login: gnome-keyring, KWallet with its Secret Service bridge, or KeePassXC with Secret Service turned on

Set up the VPN connection itself first: import your `.ovpn` file with `nmcli connection import type openvpn file client.ovpn` or with `nm-connection-editor`. The plugin does not create connections.

## Install

Clone the repository into the DMS plugins folder under the name `otpVpn`, then enable it:

```sh
cd ~/.config/DankMaterialShell/plugins
git clone https://github.com/ordoghl/dux-vpn-sophos.git otpVpn
dms ipc call plugins enable otpVpn
```

Add "OTP VPN" to the bar in DMS Settings. If you also have the built-in VPN widget on the bar, you can remove it.

## Usage

Open the popout from the bar icon. The first time, it opens in edit mode:

1. Pick the connection. If NetworkManager has only one VPN, it is already selected.
2. Check the username.
3. Type your password without the code and press Save.

After that, open the popout, type the code from your authenticator app and press Enter. The icon in the bar turns into a lock while connected.

The pencil button opens the edit panel again. There you can switch connections, change the username, replace the password or delete it from the keyring ("Forget"). "Advanced" opens `nm-connection-editor` for the server address, certificates and the other settings.

## Where your data goes

| Data | Stored in |
| --- | --- |
| Password (without the code) | Keyring, as a Secret Service item with attributes `service=dms-otp-vpn` and `uuid=<connection UUID>` |
| Server, username, certificates and the rest of the connection | The NetworkManager connection, unchanged |
| Selected connection UUID | DMS plugin settings (`plugin_settings.json`) |
| 2FA code | Nowhere |

The password and the code never appear on a command line, where other users could read them from `/proc`. The widget passes them to `vpnctl.sh` on stdin. To connect, the script writes `vpn.secrets.password:<password><code>` to a file with mode 0600 in `$XDG_RUNTIME_DIR`, runs `nmcli connection up ... passwd-file <file>`, and deletes the file when `nmcli` exits.

To look at the stored item or delete it outside the plugin:

```sh
secret-tool search service dms-otp-vpn
secret-tool clear service dms-otp-vpn uuid <connection UUID>
```

## Command-line helper

The widget does all its work through `vpnctl.sh`, which you can also run yourself:

```sh
./vpnctl.sh list                          # UUID and name of every VPN connection
./vpnctl.sh info <uuid>                   # state, name, user, server, IP, password saved (1/0)
./vpnctl.sh setpass <uuid>                # reads the password from stdin; an empty line deletes it
./vpnctl.sh setuser <uuid> <username>
echo 123456 | ./vpnctl.sh connect <uuid>
./vpnctl.sh disconnect <uuid>
./vpnctl.sh editor <uuid>                 # opens nm-connection-editor
```

## Troubleshooting

**Login fails with the right code.** Codes from authenticator apps change every 30 seconds, and the server may refuse a code that was already used once. Wait for the next one. If it still fails, test the same connection by hand with `nmcli --ask connection up "<name>"` and type `password+code`. If that fails too, the problem is in the connection, not the plugin. `journalctl -u NetworkManager -f` shows what the OpenVPN client reports.

**Another password dialog appears.** NetworkManager gets the password from secret agents, and the shell or a keyring may run one besides `nmcli`. If a dialog from one of them opens on connect, set the connection to ask for the password every time instead of letting an agent store it:

```sh
nmcli connection modify "<name>" +vpn.data password-flags=2
```

**"No saved password" although you saved one.** The keyring is probably locked. Unlock it (for example with Seahorse for gnome-keyring) and try again.

**After editing the plugin files**, reload it with `dms ipc call plugins reload otpVpn`.

## Credits

Written by [Claude Code](https://claude.com/claude-code).

## License

MIT, see [LICENSE](LICENSE).
