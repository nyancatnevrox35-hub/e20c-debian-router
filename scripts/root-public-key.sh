#!/bin/bash
set -euo pipefail

# Emit only the public key, without comments or authorized_keys options.
key="${ROOT_SSH_PUBLIC_KEY:-}"
# A copied .pub file may include a final LF or CRLF. Reject embedded newlines.
key="${key%$'\n'}"
key="${key%$'\r'}"
if [[ -z "$key" || "$key" == *$'\n'* || "$key" == *$'\r'* ]]; then
    echo 'Set ROOT_SSH_PUBLIC_KEY to one OpenSSH public key (.pub).' >&2
    exit 1
fi
read -r kind data _ <<< "$key"
case "$kind" in
    ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521) ;;
    *) echo 'Unsupported SSH public key type.' >&2; exit 1 ;;
esac
printf '%s %s\n' "$kind" "$data" | ssh-keygen -lf - >/dev/null
printf '%s %s\n' "$kind" "$data"
