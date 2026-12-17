#!/bin/bash
set -euo pipefail
umask 077

peer=/etc/ppp/peers/wan-pppoe
dropin=/etc/systemd/network/21-wan.network.d/90-pppoe.conf
unit=pppoe-wan.service

usage() {
    echo 'Usage: setup-pppoe <username> [password] | setup-pppoe --disable' >&2
    exit 2
}

# Serialize changes without holding the lock while waiting for a password.
lock_setup() {
    exec 9>/run/setup-pppoe.lock
    flock -n 9 || { echo 'Another PPPoE setup is running.' >&2; exit 1; }
}

if [[ "${1:-}" == --disable ]]; then
    [[ $# == 1 ]] || usage
    lock_setup
    systemctl disable --now "$unit"
    rm -f -- "$dropin"
    networkctl reload
    networkctl reconfigure wan0
    rm -f -- "$peer"
    echo 'PPPoE disabled. Restored the original wan0 network configuration.'
    exit 0
fi

[[ $# == 1 || $# == 2 ]] || usage
username=$1
if [[ $# == 1 ]]; then
    IFS= read -rs -p 'PPPoE password: ' password
    printf '\n' >&2
else
    # Backwards compatibility. Prefer the prompt to avoid shell history and argv.
    password=$2
fi

# pppd uses 256-byte buffers and a quoted word parser, not shell quoting.
export LC_ALL=C
for value in "$username" "$password"; do
    if [[ -z "$value" || ${#value} -gt 255 || "$value" == *[[:cntrl:]]* ]]; then
        echo 'Username and password must each contain 1–255 bytes without control characters.' >&2
        exit 2
    fi
done
quote_ppp() {
    local value=${1//\\/\\\\}
    printf '"%s"' "${value//\"/\\\"}"
}

lock_setup
mkdir -p /etc/ppp/peers
install -d -m 0755 "${dropin%/*}"
peer_tmp=
net_tmp=
cleanup() {
    if [[ -n "$peer_tmp" ]]; then rm -f -- "$peer_tmp"; fi
    if [[ -n "$net_tmp" ]]; then rm -f -- "$net_tmp"; fi
}
trap cleanup EXIT

# Keep both credentials in one root-only peer file, without changing shared
# PAP/CHAP secrets. A leading @ is literal in the pppd password option.
peer_tmp=$(mktemp "$peer.XXXXXX")
cat > "$peer_tmp" <<EOF
plugin rp-pppoe.so
wan0
user $(quote_ppp "$username")
password $(quote_ppp "$password")
ifname ppp0
noipdefault
defaultroute
replacedefaultroute
+ipv6
hide-password
lcp-echo-interval 20
lcp-echo-failure 3
noauth
persist
maxfail 0
holdoff 5
mtu 1492
mru 1492
EOF

# Preserve the base WAN configuration and never bounce the LAN interface.
net_tmp=$(mktemp "$dropin.XXXXXX")
cat > "$net_tmp" <<'EOF'
[Network]
DHCP=no
IPv6AcceptRA=no
LinkLocalAddressing=no
ConfigureWithoutCarrier=yes
EOF
chmod 0644 "$net_tmp"
mv -f -- "$peer_tmp" "$peer"
peer_tmp=
if ! cmp -s "$net_tmp" "$dropin"; then
    mv -f -- "$net_tmp" "$dropin"
    net_tmp=
    networkctl reload
    networkctl reconfigure wan0
fi
systemctl enable "$unit"
systemctl restart "$unit"
echo 'PPPoE started. Check systemctl status pppoe-wan.service and ip -br addr show ppp0.'
