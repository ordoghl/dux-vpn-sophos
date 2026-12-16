# OTP VPN (DMS plugin)

DankBar widget for a NetworkManager VPN where the server wants the 2FA code
glued to the end of the password (Sophos SSL VPN and similar).

- Password is kept in the keyring (Secret Service, `secret-tool`), under
  `service=dms-otp-vpn uuid=<connection uuid>`.
- Server, certificates, username and the rest stay in the NetworkManager
  connection.
- To connect you type only the 2FA code. The plugin sends `password + code`
  to NetworkManager through a 0600 file in `$XDG_RUNTIME_DIR` that is deleted
  right after `nmcli connection up` returns.

## Popout

- State: connected / connecting / disconnected, username, VPN IP.
- Connect: 2FA code field, Enter or the Connect button.
- Disconnect.
- Edit (pencil): pick the connection, change the username, save or forget the
  password. "Advanced" opens `nm-connection-editor` for everything else.

## Install

```sh
ln -s ~/src/niri/vpn ~/.config/DankMaterialShell/plugins/otpVpn
dms ipc call plugins enable otpVpn
```

Then add "OTP VPN" to the bar in Settings. After editing the files:
`dms ipc call plugins reload otpVpn`.

## Helper

`vpnctl.sh` does all the work and can be run by hand:

```sh
./vpnctl.sh list
./vpnctl.sh info <uuid>
./vpnctl.sh setpass <uuid>        # reads the password from stdin
echo 123456 | ./vpnctl.sh connect <uuid>
./vpnctl.sh disconnect <uuid>
```

Needs `nmcli`, `secret-tool` (libsecret) and a running keyring
(gnome-keyring, KeePassXC with Secret Service, ...).
