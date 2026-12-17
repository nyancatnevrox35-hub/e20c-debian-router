#!/bin/bash
set -euo pipefail

WAN_NET="/etc/systemd/network/21-wan.network"
PEER_FILE="/etc/ppp/peers/wan-pppoe"

usage() {
    cat <<'EOF'
Usage:
  setup-pppoe <username> <password>   Enable PPPoE dial-up on wan0 (disables WAN DHCP)
  setup-pppoe --disable               Disable PPPoE and restore DHCP on wan0
EOF
    exit 1
}

if [[ "${1:-}" == "--disable" ]]; then
    systemctl disable --now pppoe-wan.service 2>/dev/null || true
    cat <<'EOF' > "${WAN_NET}"
[Match]
Name=wan0

[Network]
DHCP=yes
IPv6AcceptRA=yes

[DHCPv4]
UseDNS=yes
RouteMetric=100
EOF
    systemctl restart systemd-networkd.service
    echo "PPPoE disabled. wan0 restored to DHCP + IPv6 RA."
    exit 0
fi

if [[ $# -ne 2 ]]; then
    usage
fi

PPPOE_USER="$1"
PPPOE_PASS="$2"

mkdir -p /etc/ppp/peers

cat <<EOF > "${PEER_FILE}"
plugin rp-pppoe.so
wan0
user "${PPPOE_USER}"
ifname ppp0
noipdefault
defaultroute
replacedefaultroute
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

# Update CHAP & PAP secrets safely
for secret_file in /etc/ppp/chap-secrets /etc/ppp/pap-secrets; do
    touch "${secret_file}"
    chmod 600 "${secret_file}"
    grep -vF "\"${PPPOE_USER}\" * " "${secret_file}" > "${secret_file}.tmp" || true
    printf '"%s" * "%s" *\n' "${PPPOE_USER}" "${PPPOE_PASS}" >> "${secret_file}.tmp"
    mv "${secret_file}.tmp" "${secret_file}"
    chmod 600 "${secret_file}"
done

# Keep wan0 carrier UP via systemd-networkd without DHCP conflicting with pppd
cat <<'EOF' > "${WAN_NET}"
[Match]
Name=wan0

[Network]
DHCP=no
IPv6AcceptRA=no
LinkLocalAddressing=no
ConfigureWithoutCarrier=yes
EOF

systemctl restart systemd-networkd.service
systemctl enable --now pppoe-wan.service

echo "PPPoE enabled on wan0 (interface ppp0). Check status with:"
echo "  systemctl status pppoe-wan.service"
echo "  ip -br addr show ppp0"
