#!/usr/bin/env bash
# Prompts for credentials and the sam user password, injects them into
# unattend.ks, downloads the latest Fedora netinstall ISO, and builds
# a bootable ISO via mkksiso.
#
# Usage:
#   ./build-iso.sh [output.iso]
#
# Requires: mkksiso (from lorax or lorax-lmc-novirt), openssl

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARCH=$(uname -m)
OUTPUT_ISO="${1:-fedora-kde.iso}"

# Escape & and \ so values are safe in sed replacement strings
escape_sed() { printf '%s' "$1" | sed 's/[&\]/\\&/g'; }

# --- Fileshare credentials ---
read -rp "Fileshare username: " KS_USER

while true; do
    read -rsp "Fileshare password: " KS_PASS; echo
    read -rsp "Confirm fileshare password: " KS_PASS2; echo
    [[ "$KS_PASS" == "$KS_PASS2" ]] && break
    echo "Passwords do not match, try again."
done
unset KS_PASS2

# --- sam user password ---
while true; do
    read -rsp "Password for user 'sam': " USER_PASS; echo
    read -rsp "Confirm password for user 'sam': " USER_PASS2; echo
    [[ "$USER_PASS" == "$USER_PASS2" ]] && break
    echo "Passwords do not match, try again."
done
unset USER_PASS2

USER_HASH=$(openssl passwd -6 "$USER_PASS")
unset USER_PASS

# --- Download latest Fedora netinstall ISO ---
echo
echo "Detecting latest Fedora version..."
FEDORA_VER=$(curl -s https://dl.fedoraproject.org/pub/fedora/linux/releases/ \
    | grep -oP '(?<=href=")[0-9]+(?=/)' | sort -n | tail -1)
echo "Latest Fedora: ${FEDORA_VER}"

ISO_NAME="Fedora-Everything-netinstall-${ARCH}-${FEDORA_VER}.iso"
ISO_URL="https://download.fedoraproject.org/pub/fedora/linux/releases/${FEDORA_VER}/Everything/${ARCH}/iso/${ISO_NAME}"
NETINSTALL_ISO="$SCRIPT_DIR/$ISO_NAME"

echo "Downloading ${ISO_NAME}..."
curl -L --progress-bar -o "$NETINSTALL_ISO" "$ISO_URL"

# --- Inject credentials and password hash into kickstart ---
TMP_KS=$(mktemp /tmp/unattend-XXXXXX.ks)
trap 'rm -f "$TMP_KS"' EXIT

sed \
    -e "s|KS_USER=\"CHANGEME\"|KS_USER=\"$(escape_sed "$KS_USER")\"|" \
    -e "s|KS_PASS=\"CHANGEME\"|KS_PASS=\"$(escape_sed "$KS_PASS")\"|" \
    -e "s|CHANGEME_HASH|$(escape_sed "$USER_HASH")|" \
    "$SCRIPT_DIR/unattend.ks" > "$TMP_KS"

unset KS_PASS USER_HASH

echo "Building ISO: $OUTPUT_ISO"
mkksiso --ks "$TMP_KS" "$NETINSTALL_ISO" "$OUTPUT_ISO"
echo "Done: $OUTPUT_ISO"
