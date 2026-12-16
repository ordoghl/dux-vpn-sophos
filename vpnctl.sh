#!/usr/bin/env bash
# Helper for the OTP VPN plugin. Talks to NetworkManager (nmcli) and the
# Secret Service keyring (secret-tool).
#
# Secrets never travel on the command line (visible in /proc): the password
# and the 2FA code come in on stdin, and the combined password reaches nmcli
# through a 0600 file in $XDG_RUNTIME_DIR that is deleted on exit.
#
#   vpnctl.sh list                  uuid<TAB>name for every VPN connection
#   vpnctl.sh info <uuid>           state<TAB>name<TAB>user<TAB>remote<TAB>ip<TAB>haspass
#   vpnctl.sh connect <uuid>        stdin: 2FA code
#   vpnctl.sh disconnect <uuid>
#   vpnctl.sh setpass <uuid>        stdin: password (empty line deletes it)
#   vpnctl.sh setuser <uuid> <user>
#   vpnctl.sh editor <uuid>         open nm-connection-editor for the connection

set -euo pipefail

SERVICE="dms-otp-vpn"

die() { printf '%s\n' "$*" >&2; exit 1; }

need_uuid() {
    [[ "${1:-}" =~ ^[0-9a-fA-F-]{36}$ ]] || die "No VPN connection selected"
}

lookup_pass() {
    secret-tool lookup service "$SERVICE" uuid "$1" 2>/dev/null || true
}

# Get one value out of vpn.data ("key = value, key = value, ...").
vpn_data_value() {
    local key="$1" data="$2"
    printf '%s' "$data" | sed -E 's/\\,/\x01/g' | tr ',' '\n' | tr '\001' ',' |
        sed -nE "s/^ *$key = (.*)$/\1/p" | sed 's/\\:/:/g' | head -n1
}

cmd_list() {
    nmcli -t -f UUID,TYPE,NAME connection show |
        awk -F: '$2 == "vpn" || $2 == "wireguard" { name = $0; sub(/^[^:]*:[^:]*:/, "", name); gsub(/\\:/, ":", name); print $1 "\t" name }'
}

cmd_info() {
    local uuid="$1" name data user remote state ip haspass
    name=$(nmcli -g connection.id connection show "$uuid" 2>/dev/null) || die "Connection not found"
    data=$(nmcli -g vpn.data connection show "$uuid" 2>/dev/null || true)
    user=$(vpn_data_value username "$data")
    remote=$(vpn_data_value remote "$data")
    state=$(nmcli -g GENERAL.STATE connection show "$uuid" 2>/dev/null | head -n1 || true)
    ip=""
    if [[ "$state" == "activated" ]]; then
        ip=$(nmcli -g IP4.ADDRESS connection show "$uuid" 2>/dev/null | head -n1 | cut -d'|' -f1 | sed 's/ //g' || true)
    fi
    [[ -n "$(lookup_pass "$uuid")" ]] && haspass=1 || haspass=0
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${state:-disconnected}" "$name" "$user" "$remote" "$ip" "$haspass"
}

cmd_connect() {
    local uuid="$1" otp pass tmp out
    IFS= read -r otp || true
    otp="${otp//[[:space:]]/}"
    [[ -n "$otp" ]] || die "Enter the 2FA code"
    pass=$(lookup_pass "$uuid")
    [[ -n "$pass" ]] || die "No saved password. Use Edit to save it."

    umask 077
    tmp=$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/otp-vpn.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    printf 'vpn.secrets.password:%s%s\n' "$pass" "$otp" >"$tmp"
    unset pass otp

    if ! out=$(nmcli --wait 90 connection up uuid "$uuid" passwd-file "$tmp" 2>&1); then
        # nmcli prints a long hint about journalctl; keep the useful first line.
        die "$(printf '%s\n' "$out" | grep -m1 -E 'Error|error' || printf '%s' "$out" | head -n1)"
    fi
}

cmd_disconnect() {
    nmcli connection down uuid "$1" >/dev/null
}

cmd_setpass() {
    local uuid="$1" name pass
    IFS= read -r pass || true
    if [[ -z "$pass" ]]; then
        secret-tool clear service "$SERVICE" uuid "$uuid" 2>/dev/null || true
        return
    fi
    name=$(nmcli -g connection.id connection show "$uuid" 2>/dev/null || echo "$uuid")
    printf '%s' "$pass" | secret-tool store --label="OTP VPN: $name" service "$SERVICE" uuid "$uuid"
}

cmd_setuser() {
    local uuid="$1" user="${2:-}"
    [[ -n "$user" ]] || die "Username is empty"
    nmcli connection modify uuid "$uuid" +vpn.data "username=$user"
}

cmd_editor() {
    setsid -f nm-connection-editor --edit "$1" >/dev/null 2>&1
}

cmd="${1:-}"
shift || true
case "$cmd" in
    list) cmd_list ;;
    info) need_uuid "${1:-}"; cmd_info "$1" ;;
    connect) need_uuid "${1:-}"; cmd_connect "$1" ;;
    disconnect) need_uuid "${1:-}"; cmd_disconnect "$1" ;;
    setpass) need_uuid "${1:-}"; cmd_setpass "$1" ;;
    setuser) need_uuid "${1:-}"; cmd_setuser "$1" "${2:-}" ;;
    editor) need_uuid "${1:-}"; cmd_editor "$1" ;;
    *) die "usage: $0 list|info|connect|disconnect|setpass|setuser|editor" ;;
esac
