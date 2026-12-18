#!/usr/bin/env bash
# Helper for the OTP VPN plugin. Talks to NetworkManager (nmcli) and the
# Secret Service keyring (secret-tool).
#
# Secrets never travel on the command line (visible in /proc): the password
# and the 2FA code come in on stdin, and the combined password reaches nmcli
# through a 0600 file in $XDG_RUNTIME_DIR that is deleted on exit.
#
#   vpnctl.sh list                  uuid<TAB>name for every VPN connection
#   vpnctl.sh info <uuid>           state<TAB>name<TAB>user<TAB>remote<TAB>ip<TAB>haspass<TAB>hastotp
#   vpnctl.sh connect <uuid>        stdin: 2FA code (empty: generate it from the saved TOTP secret)
#   vpnctl.sh disconnect <uuid>
#   vpnctl.sh setpass <uuid>        stdin: password (empty line deletes it)
#   vpnctl.sh settotp <uuid>        stdin: TOTP secret or link, see totp.py (empty line deletes it)
#   vpnctl.sh totp <uuid>           print the current code from the saved secret
#   vpnctl.sh setuser <uuid> <user>
#   vpnctl.sh getsplit <uuid>       1 if only the VPN's own networks go through it (never-default), else 0
#   vpnctl.sh setsplit <uuid> 1|0   set that; takes effect on the next connect
#   vpnctl.sh editor <uuid>         open nm-connection-editor for the connection

set -euo pipefail

SERVICE="dms-otp-vpn"
# Own service name: a lookup matches every item that has the given attributes,
# so an item with service=dms-otp-vpn and one more attribute would be found by
# the password lookup too.
TOTP_SERVICE="dms-otp-vpn-totp"

die() { printf '%s\n' "$*" >&2; exit 1; }

# The file holding password+code for nmcli. Global, so the EXIT trap still sees
# it after cmd_connect returns (a local would be unset there and trip set -u).
PASSFILE=""
remove_passfile() {
    if [[ -n "$PASSFILE" ]]; then
        rm -f -- "$PASSFILE"
        PASSFILE=""
    fi
}
trap remove_passfile EXIT
trap 'exit 130' INT TERM HUP

need_uuid() {
    [[ "${1:-}" =~ ^[0-9a-fA-F-]{36}$ ]] || die "No VPN connection selected"
}

lookup_pass() {
    secret-tool lookup service "$SERVICE" uuid "$1" 2>/dev/null || true
}

lookup_totp() {
    secret-tool lookup service "$TOTP_SERVICE" uuid "$1" 2>/dev/null || true
}

# Current TOTP code for the secret on stdin; see totp.py for the accepted formats.
# Mode "fresh" waits for the next code when the current one has < 5 s left.
totp_code() {
    python3 -I "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/totp.py" "$1"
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
    local uuid="$1" name data user remote state ip haspass hastotp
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
    [[ -n "$(lookup_totp "$uuid")" ]] && hastotp=1 || hastotp=0
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${state:-disconnected}" "$name" "$user" "$remote" "$ip" "$haspass" "$hastotp"
}

cmd_connect() {
    local uuid="$1" otp pass secret out rc=0
    IFS= read -r otp || true
    otp="${otp//[[:space:]]/}"
    if [[ -z "$otp" ]]; then
        secret=$(lookup_totp "$uuid")
        [[ -n "$secret" ]] || die "Enter the 2FA code"
        otp=$(printf '%s' "$secret" | totp_code fresh) || die "Could not generate the 2FA code"
        unset secret
    fi
    pass=$(lookup_pass "$uuid")
    [[ -n "$pass" ]] || die "No saved password. Use Edit to save it."

    umask 077
    PASSFILE=$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/otp-vpn.XXXXXX")
    printf 'vpn.secrets.password:%s%s\n' "$pass" "$otp" >"$PASSFILE"
    unset pass otp

    out=$(nmcli --wait 90 connection up uuid "$uuid" passwd-file "$PASSFILE" 2>&1) || rc=$?
    remove_passfile
    if ((rc != 0)); then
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

cmd_settotp() {
    local uuid="$1" name secret
    IFS= read -r secret || true
    secret="${secret#"${secret%%[![:space:]]*}"}"
    secret="${secret%"${secret##*[![:space:]]}"}"
    if [[ -z "$secret" ]]; then
        secret-tool clear service "$TOTP_SERVICE" uuid "$uuid" 2>/dev/null || true
        return
    fi
    # Refuse to store something that cannot produce a code.
    printf '%s' "$secret" | totp_code check >/dev/null
    name=$(nmcli -g connection.id connection show "$uuid" 2>/dev/null || echo "$uuid")
    printf '%s' "$secret" | secret-tool store --label="OTP VPN TOTP: $name" service "$TOTP_SERVICE" uuid "$uuid"
}

cmd_totp() {
    local secret
    secret=$(lookup_totp "$1")
    [[ -n "$secret" ]] || die "No saved TOTP secret"
    printf '%s' "$secret" | totp_code check
}

cmd_setuser() {
    local uuid="$1" user="${2:-}"
    [[ -n "$user" ]] || die "Username is empty"
    nmcli connection modify uuid "$uuid" +vpn.data "username=$user"
}

cmd_getsplit() {
    local v
    v=$(nmcli -g ipv4.never-default connection show "$1" 2>/dev/null) || die "Connection not found"
    [[ "$v" == yes ]] && echo 1 || echo 0
}

# Servers like Sophos may push a default route without passing internet traffic
# on; never-default keeps the pushed company routes but not the default route.
cmd_setsplit() {
    local v
    case "${2:-}" in
        1) v=yes ;;
        0) v=no ;;
        *) die "usage: setsplit <uuid> 1|0" ;;
    esac
    nmcli connection modify uuid "$1" ipv4.never-default "$v" ipv6.never-default "$v"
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
    settotp) need_uuid "${1:-}"; cmd_settotp "$1" ;;
    totp) need_uuid "${1:-}"; cmd_totp "$1" ;;
    setuser) need_uuid "${1:-}"; cmd_setuser "$1" "${2:-}" ;;
    editor) need_uuid "${1:-}"; cmd_editor "$1" ;;
    getsplit) need_uuid "${1:-}"; cmd_getsplit "$1" ;;
    setsplit) need_uuid "${1:-}"; cmd_setsplit "$1" "${2:-}" ;;
    *) die "usage: $0 list|info|connect|disconnect|setpass|settotp|totp|setuser|getsplit|setsplit|editor" ;;
esac
