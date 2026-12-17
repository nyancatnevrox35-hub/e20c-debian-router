#!/bin/bash
# Run without root. Redirect the setup script's files and service calls to a fixture.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export calls="$tmp/services.log"
mkdir -p "$tmp"/{run,etc/ppp,etc/systemd/network}
cp "$repo"/rootfs-overlay/etc/systemd/network/*.network "$tmp/etc/systemd/network/"
wan="$tmp/etc/systemd/network/21-wan.network"
peer="$tmp/etc/ppp/peers/wan-pppoe"
dropin="$wan.d/90-pppoe.conf"
sed -e "s|/etc/|$tmp/etc/|g" -e "s|/run/|$tmp/run/|g" "$repo/scripts/setup-pppoe.sh" > "$tmp/setup"
systemctl() { echo "systemctl $*" >> "$calls"; }
networkctl() { echo "networkctl $*" >> "$calls"; }
export -f systemctl networkctl

for file in "$tmp/etc/ppp"/{chap,pap}-secrets; do echo existing > "$file"; done
# The dollar sign and digit are literal password characters.
# shellcheck disable=SC2016
printf '%s\n' '@test"p\q # $1' | bash "$tmp/setup" 'test\user "name"' > "$tmp/output"
grep -Fxq 'user "test\\user \"name\""' "$peer"
# shellcheck disable=SC2016
grep -Fxq 'password "@test\"p\\q # $1"' "$peer"
grep -Fxq 'DHCP=no' "$dropin"
grep -Fxq 'RequiredForOnline=no' "$wan"
[[ $(stat -c %a "$peer") == 600 && $(stat -c %a "$dropin") == 644 ]]
if grep -Fq '@test' "$tmp/output"; then exit 1; fi
cp "$peer" "$tmp/original"
cp "$calls" "$tmp/original-calls"
for invalid in '' $'a\nb' $'a\rb' "$(printf '%0256d' 1)"; do
    if bash "$tmp/setup" account "$invalid" 2>/dev/null; then exit 1; fi
done
cmp "$tmp/original" "$peer"
cmp "$tmp/original-calls" "$calls"

bash "$tmp/setup" second 'another password' >/dev/null
grep -Fxq 'user "second"' "$peer"
grep -Fxq 'password "another password"' "$peer"
[[ $(grep -c '^systemctl restart pppoe-wan.service$' "$calls") == 2 ]]
[[ $(grep -c '^user ' "$peer") == 1 ]]
[[ $(grep -c '^password ' "$peer") == 1 ]]
bash "$tmp/setup" --disable >/dev/null
[[ ! -e "$peer" && ! -e "$dropin" ]]
grep -Fxq 'systemctl disable --now pppoe-wan.service' "$calls"
grep -Fxq 'networkctl reconfigure wan0' "$calls"
if grep -Eq 'systemd-networkd|lan0' "$calls"; then exit 1; fi
cmp "$wan" "$repo/rootfs-overlay/etc/systemd/network/21-wan.network"
for file in "$tmp/etc/ppp"/{chap,pap}-secrets; do grep -Fxq existing "$file"; done
echo "PPPoE input, permissions, redial, and DHCP restoration passed."
