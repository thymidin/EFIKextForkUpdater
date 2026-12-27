#!/bin/bash
# Essaie efi.sh sur une vraie partition EFI, dans une image disque. À lancer sur macOS, en administrateur.
# Usage : sudo efi-mac.sh <dossier contenant EFI/> <dossier de kexts préparés>
set -eu
step() { echo "::notice::$*"; }
HERE="$(cd "$(dirname "$0")/.." && pwd)"; T="$(mktemp -d)"
step "image"
hdiutil create -size 4g -type SPARSE -layout NONE -o "$T/disk" >/dev/null
step "attach"
DISK="$(hdiutil attach -nomount "$T/disk.sparseimage" | awk 'NR == 1 { print $1 }')"
trap 'hdiutil detach -force "$DISK" >/dev/null || true' EXIT
step "partition"
diskutil partitionDisk "$DISK" GPT JHFS+ Essai 100% >/dev/null
step "mount"
PART="$(basename "$DISK")s1"
# Une partition EFI toute neuve n'est pas toujours formatée.
newfs_msdos -F 32 -v EFI "/dev/r$PART" >/dev/null 2>&1 || step "newfs failed"
step "$(diskutil info "$PART" | grep -E 'Partition Type|File System Pers|Mounted|Volume Name' | tr -s ' ' | tr '\n' ';')"
if ! out="$(diskutil mount "$PART" 2>&1)"; then
    step "diskutil: $out"
    mkdir -p "$T/m"; step "mount_msdos: $(mount -t msdos "/dev/$PART" "$T/m" 2>&1 && echo works)"
    exit 1
fi
M="$(diskutil info "$PART" | sed -n 's/^ *Mount Point: *//p')"
step "copy"
cp -RX "$1/EFI" "$M/"; cp -R "$M/EFI" "$T/origine"
step "unmount"
diskutil unmount "$PART"
step "scan"
bash "$HERE/Resources/efi.sh" scan "$T/lu" "$PART" "$(id -u)" NootedRed BTLEAdvFixup ForbiddenItlwm AMDRyzenCPUPowerManagement SMCAMDProcessor AMDCCDScheduler
step "install"
bash "$HERE/Resources/efi.sh" install "$2" "$PART" "$T/sauv" "$(id -u)" "$T/lu/kexts"
[ -z "$(diskutil info "$PART" | sed -n 's/^ *Mount Point: *//p')" ]
diskutil mount "$PART"
step "check"
for k in "$2"/*.kext; do diff -r "$k" "$M/EFI/OC/Kexts/$(basename "$k")"; done
cmp "$T/origine/OC/config.plist" "$M/EFI/OC/config.plist"
[ -z "$(find "$M/EFI" -name '._*')" ]
diskutil unmount "$PART"
step "go back"
bash "$HERE/Resources/efi.sh" install "$T/sauv/kexts" "$PART" "$T/sauv2" "$(id -u)" "$2"
diskutil mount "$PART"; diff -r "$T/origine" "$M/EFI"
step "all good"
