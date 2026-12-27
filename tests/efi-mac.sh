#!/bin/bash
# Essaie efi.sh sur une vraie partition EFI, dans une image disque. À lancer sur macOS, en administrateur.
# Usage : sudo efi-mac.sh <dossier contenant EFI/> <dossier de kexts préparés>
set -eux
HERE="$(cd "$(dirname "$0")/.." && pwd)"; T="$(mktemp -d)"
hdiutil create -size 4g -type SPARSE -layout NONE -o "$T/disk" >/dev/null
DISK="$(hdiutil attach -nomount "$T/disk.sparseimage" | awk 'NR == 1 { print $1 }')"
trap 'hdiutil detach -force "$DISK" >/dev/null || true' EXIT
diskutil partitionDisk "$DISK" GPT JHFS+ Essai 100% >/dev/null
PART="$(basename "$DISK")s1"
diskutil list "$DISK"
diskutil mount "$PART"
M="$(diskutil info "$PART" | sed -n 's/^ *Mount Point: *//p')"
cp -RX "$1/EFI" "$M/"; cp -R "$M/EFI" "$T/origine"
diskutil unmount "$PART"
bash "$HERE/Resources/efi.sh" scan "$T/lu" "$PART" "$(id -u)" NootedRed BTLEAdvFixup ForbiddenItlwm AMDRyzenCPUPowerManagement SMCAMDProcessor AMDCCDScheduler
bash "$HERE/Resources/efi.sh" install "$2" "$PART" "$T/sauv" "$(id -u)" "$T/lu/kexts"
[ -z "$(diskutil info "$PART" | sed -n 's/^ *Mount Point: *//p')" ]
diskutil mount "$PART"
for k in "$2"/*.kext; do diff -r "$k" "$M/EFI/OC/Kexts/$(basename "$k")"; done
cmp "$T/origine/OC/config.plist" "$M/EFI/OC/config.plist"
[ -z "$(find "$M/EFI" -name '._*')" ]
diskutil unmount "$PART"
bash "$HERE/Resources/efi.sh" install "$T/sauv/kexts" "$PART" "$T/sauv2" "$(id -u)" "$2"
diskutil mount "$PART"; diff -r "$T/origine" "$M/EFI"
echo "OK : vraie partition EFI"
