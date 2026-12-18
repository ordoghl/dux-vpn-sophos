# OTP VPN

A [DankMaterialShell](https://github.com/AvengeMedia/DankMaterialShell) bar widget for VPNs that want the 2FA code typed straight after the password, in the same password field. Sophos SSL VPN works this way, and so do some other OpenVPN setups with one-time passwords.

NetworkManager can store the password, but then the code is missing; it can ask every time, but then you type the whole password with each login. This plugin keeps the password in your keyring and asks only for the code. If you also save the TOTP secret, it generates the code itself and you only press Connect. When you connect, it sends `password + code` to NetworkManager as the password.

The popout shows the connection state, username and VPN IP address, and has buttons to connect, disconnect and edit the saved settings.

![The popout: connect view on the left, edit view on the right](docs/screenshot.png)

![The plugin's page in DMS Settings with its two switches](docs/settings.png)

## Requirements

- DankMaterialShell 2.1 or newer (tested on 2.1.2 with Quickshell 0.3.2 on niri)
- NetworkManager with a VPN connection that already works when you type `password+code` by hand
- `secret-tool` from libsecret
- `python3`, only if you use the TOTP secret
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
3. Type your password without the code.
4. Optionally, paste the TOTP secret (see below).
5. Press Save.

After that, open the popout, type the code from your authenticator app and press Enter. With a TOTP secret saved, leave the code field empty and press Enter or Connect; a code you type still takes precedence. The icon in the bar turns into a lock while connected.

With a TOTP secret saved, a click on the bar icon connects right away, without the popout; a toast shows the error if the login fails. Right-click the icon to open the popout instead. While connected, or without a TOTP secret, a click opens the popout as usual. To have every click open the popout, turn off "Quick connect" in DMS Settings → Plugins → OTP VPN.

The pencil button opens the edit panel again. There you can switch connections, change the username, replace the password or the TOTP secret, or delete either from the keyring ("Forget password", "Forget TOTP"). "Advanced" opens `nm-connection-editor` for the server address, certificates and the other settings.

## TOTP secret

The secret is the value your authenticator app got from the QR code when you enrolled. The field accepts:

- a base32 secret, for example `JBSWY3DPEHPK3PXP`; case, spaces and dashes do not matter. Base32 has no 0 or 8, so a typed 0 counts as the letter O and 8 as B. A 1 gives an error, because it could be I or L
- a hex secret, for example `3132333435363738393031323334353637383930`, as Sophos shows for OTP tokens; write `hex:` in front if the plugin should not guess
- the `otpauth://totp/...` link from the QR code, which can also set the number of digits, the period and the algorithm (SHA1, SHA256 or SHA512)
- a Google Authenticator export link (`otpauth-migration://offline?data=...`) that contains only the VPN account; when exporting, select just that one

Some VPN portals show the secret as text next to the QR code. Otherwise decode the QR image, for example with `zbarimg qr.png`. If the secret cannot produce a code, Save fails and the error says which character is wrong.

When fewer than 5 seconds of the current code are left, the plugin waits for the next one before connecting, so the server does not get a code that expires on the way.

Saving the TOTP secret on the same machine as the password turns the login into a single factor: anyone who can unlock your session has both. Check your company's policy before you use it. Without a saved secret, nothing changes and you type the code as before.

## Where your data goes

| Data | Stored in |
| --- | --- |
| Password (without the code) | Keyring, as a Secret Service item with attributes `service=dms-otp-vpn` and `uuid=<connection UUID>` |
| TOTP secret (optional) | Keyring, as a separate item with attributes `service=dms-otp-vpn-totp` and `uuid=<connection UUID>` |
| Server, username, certificates and the rest of the connection | The NetworkManager connection, unchanged |
| Selected connection UUID | DMS plugin settings (`plugin_settings.json`) |
| 2FA code | Nowhere |

The password, the TOTP secret and the code never appear on a command line, where other users could read them from `/proc`. The widget passes them to `vpnctl.sh` on stdin, and the script passes the TOTP secret to `python3` on stdin as well. To connect, the script writes `vpn.secrets.password:<password><code>` to a file with mode 0600 in `$XDG_RUNTIME_DIR`, runs `nmcli connection up ... passwd-file <file>`, and deletes the file when `nmcli` exits.

To look at the stored items or delete them outside the plugin:

```sh
secret-tool search service dms-otp-vpn
secret-tool search service dms-otp-vpn-totp
secret-tool clear service dms-otp-vpn uuid <connection UUID>
secret-tool clear service dms-otp-vpn-totp uuid <connection UUID>
```

## Command-line helper

The widget does all its work through `vpnctl.sh`, which you can also run yourself:

```sh
./vpnctl.sh list                          # UUID and name of every VPN connection
./vpnctl.sh info <uuid>                   # state, name, user, server, IP, password saved, TOTP saved (1/0)
./vpnctl.sh setpass <uuid>                # reads the password from stdin; an empty line deletes it
./vpnctl.sh settotp <uuid>                # reads the TOTP secret or otpauth:// link from stdin; an empty line deletes it
./vpnctl.sh totp <uuid>                   # prints the current code from the saved secret
./vpnctl.sh setuser <uuid> <username>
./vpnctl.sh getsplit <uuid>               # 1 if only the server's networks go through the VPN, else 0
./vpnctl.sh setsplit <uuid> 1|0           # change that; takes effect on the next connect
echo 123456 | ./vpnctl.sh connect <uuid>
echo | ./vpnctl.sh connect <uuid>         # generates the code from the saved TOTP secret
./vpnctl.sh disconnect <uuid>
./vpnctl.sh editor <uuid>                 # opens nm-connection-editor
```

## Troubleshooting

**Login fails with the right code.** Codes from authenticator apps change every 30 seconds, and the server may refuse a code that was already used once. Wait for the next one. With a saved TOTP secret, compare `./vpnctl.sh totp <uuid>` with the code in your authenticator app; if they differ, the secret is wrong or your clock is off (`timedatectl` shows whether it is synchronized). If it still fails, test the same connection by hand with `nmcli --ask connection up "<name>"` and type `password+code`. If that fails too, the problem is in the connection, not the plugin. `journalctl -u NetworkManager -f` shows what the OpenVPN client reports.

**The internet stops working while the VPN is connected.** The server sends a default route, so all traffic goes into the tunnel, but it does not pass internet traffic on. Sophos firewalls are often set up this way. Turn on "Send only company traffic through the VPN" in DMS Settings → Plugins → OTP VPN and connect again. Then only the networks the server lists go through the tunnel, and names in the domains the server sends are still resolved by the company DNS. The switch sets `ipv4.never-default` and `ipv6.never-default` on the NetworkManager connection; nm-connection-editor shows it as "Use this connection only for resources on its network". Hosts the company did not list then go over your normal connection; ask your admin if one of them must go through the VPN.

**Another password dialog appears.** NetworkManager gets the password from secret agents, and the shell or a keyring may run one besides `nmcli`. If a dialog from one of them opens on connect, set the connection to ask for the password every time instead of letting an agent store it:

```sh
nmcli connection modify "<name>" +vpn.data password-flags=2
```

**"No saved password" although you saved one.** The keyring is probably locked. Unlock it (for example with Seahorse for gnome-keyring) and try again.

**The settings page says "Failed to load settings"**, and the DMS log shows `File name case mismatch`. This happens when the plugin folder is a symlink whose name ends like the target folder's name in different case, for example `plugins/otpVpn` pointing to `~/src/vpn`. Qt compares the link path and the real path from the end and takes `Vpn` and `vpn` for a case error. Rename the link (the name does not matter, DMS reads the plugin ID from `plugin.json`) or the folder, then run `dms ipc call plugin-scan rescan otpVpn`.

**After editing the plugin files**, reload it with `dms ipc call plugins reload otpVpn`.

## Credits

Written by [Claude Code](https://claude.com/claude-code).

## License

MIT, see [LICENSE](LICENSE).
