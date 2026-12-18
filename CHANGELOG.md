# 1.4.1

- [OTHER] Changelog lists the README changes that shipped in 1.4.0

# 1.4.0

- [FEATURE] Settings switch "Send only company traffic through the VPN" for servers that push a default route but do not pass internet traffic on; it sets never-default on the NetworkManager connection
- [FEATURE] `vpnctl.sh getsplit` and `setsplit` to read and change that setting from the shell
- [OTHER] README troubleshooting entry for losing the internet while connected
- [OTHER] README settings screenshot shows the new switch

# 1.3.1

- [OTHER] README shows a screenshot of the settings page

# 1.3.0

- [FEATURE] Settings page with a "Quick connect" switch (on by default); turned off, a click on the bar icon always opens the popout

# 1.2.1

- [BUGFIX] Fix every connect reporting "VPN connection failed" although the VPN came up: the helper's exit handler used a variable that no longer existed and aborted the script
- [BUGFIX] Delete the temporary file holding password and 2FA code as soon as `nmcli` returns, also when the helper is interrupted. Before, every connect left one in `$XDG_RUNTIME_DIR`; remove old ones with `rm -f "$XDG_RUNTIME_DIR"/otp-vpn.*`

# 1.2.0

- [FEATURE] Clicking the bar icon connects right away when disconnected and a TOTP secret is saved; right click always opens the popout
- [ENHANCEMENT] Show a toast when an action fails while the popout is closed

# 1.1.0

- [FEATURE] Optional TOTP secret in the edit panel, stored in the keyring as a separate item (`service=dms-otp-vpn-totp`). With one saved, the 2FA code field is optional and the code is generated; a typed code still takes precedence
- [FEATURE] Accept the TOTP secret as base32, hex, `otpauth://totp/` link or Google Authenticator export link with one account
- [FEATURE] `vpnctl.sh settotp` to save or delete the TOTP secret and `vpnctl.sh totp` to print the current code
- [ENHANCEMENT] Wait for the next TOTP code before connecting when the current one has less than 5 seconds left
- [ENHANCEMENT] Read 0 and 8 in a base32 secret as O and B; a rejected secret gets an error that names the wrong character's position and kind without showing the secret
- [ENHANCEMENT] Split "Forget" into "Forget password" and "Forget TOTP" on their own row
- [ENHANCEMENT] `vpnctl.sh info` prints a seventh field telling whether a TOTP secret is saved
- [OTHER] `python3` is needed when a TOTP secret is used

# 1.0.0

- [FEATURE] DankBar widget for NetworkManager VPNs that want the 2FA code appended to the password, such as Sophos SSL VPN. The password stays in the keyring, the popout asks only for the code
- [FEATURE] Popout with connection state, username and VPN IP, connect and disconnect
- [FEATURE] Edit panel to pick the connection, change the username, save or delete the password, and open `nm-connection-editor`
- [FEATURE] `vpnctl.sh` helper for the same actions from the shell
- [OTHER] Requires DankMaterialShell 2.1 or newer
- [OTHER] README with screenshot, MIT license
