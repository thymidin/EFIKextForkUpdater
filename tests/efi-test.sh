#!/bin/bash
# Essaie efi.sh sur une copie d'EFI, avec de faux diskutil et nvram.
# Usage : efi-test.sh <dossier contenant EFI/> <dossier de kexts préparés>
set -u
NEWK="$2"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
export FAKE="$T"
mkdir -p "$T/bin" "$T/disk0s1" "$T/disk1s1/EFI/Microsoft"
cp -R "$1/EFI" "$T/disk0s1/"
cat > "$T/bin/diskutil" <<'X'
#!/bin/bash
case "$1" in
info) d="$2"; [ "$d" = AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE ] && d=disk0s1
      [ -d "$FAKE/$d" ] || exit 1
      echo "   Device Identifier:         $d"
      if [ -f "$FAKE/$d.on" ]; then echo "   Mount Point:               $FAKE/$d"; fi ;;
mount) touch "$FAKE/$2.on" ;;
unmount) rm -f "$FAKE/$2.on" ;;
list) echo "   1:                        EFI ⁨EFI⁩                     209.7 MB   disk0s1"
      echo "   2:                 Apple_APFS ⁨Container disk2⁩         500.0 GB   disk0s2"
      echo "   1:                        EFI ⁨NO NAME⁩                 104.9 MB   disk1s1" ;;
esac
X
cat > "$T/bin/nvram" <<'X'
#!/bin/bash
[ -f "$FAKE/bootpath" ] || exit 1
printf '%s\tPciRoot(0x0)/Pci(0x2,0x4)/NVMe(0x1,00-00)/HD(1,GPT,AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE,0x28,0x64000)/\\EFI\\OC\\OpenCore.efi\n' "$1"
X
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
bad=0
ok() { if eval "$2"; then echo "ok    $1"; else echo "ÉCHEC $1"; bad=1; fi; }
S="$HERE/Resources/efi.sh"; KX="$T/disk0s1/EFI/OC/Kexts"; U="$(id -u)"
cp -R "$T/disk0s1/EFI" "$T/origine"

out="$(bash "$S" scan "$T/lu" auto "$U")"
ok "lecture : partition trouvée sans boot-path" '[ "$out" = PART=disk0s1 ]'
ok "lecture : kexts copiés en entier" 'diff -r "$T/lu/kexts" "$T/origine/OC/Kexts"'
ok "lecture : EFI démontée et intacte" '[ ! -f "$T/disk0s1.on" ] && diff -r "$T/origine" "$T/disk0s1/EFI"'
touch "$T/bootpath"; mkdir -p "$T/disk1s1/EFI/OC/Kexts"; touch "$T/disk1s1/EFI/OC/config.plist"
ok "boot-path choisit entre deux OpenCore" '[ "$(bash "$S" scan "$T/lu2" auto "$U")" = PART=disk0s1 ]'
rm "$T/bootpath"
ok "deux OpenCore sans boot-path : demande" 'bash "$S" scan "$T/lu3" auto "$U" 2>&1 | grep -q "CHOIX: disk0s1 disk1s1"'

bash "$S" install "$NEWK" disk0s1 "$T/sauv" "$U" "$T/lu/kexts" >/dev/null; code=$?
ok "installation réussie" '[ $code -eq 0 ]'
ok "nouveaux kexts en place" 'for k in "$NEWK"/*.kext; do diff -r "$k" "$KX/$(basename "$k")" || exit 1; done'
ok "sauvegarde identique aux anciens" 'for k in "$T/sauv/kexts"/*.kext; do diff -r "$k" "$T/origine/OC/Kexts/$(basename "$k")" || exit 1; done'
ok "anciens gardés sur l'EFI" 'diff -r "$T/origine/OC/Kexts/NootedRed.kext" "$T/disk0s1/EFIKextForkUpdater/precedent/NootedRed.kext"'
ok "config.plist intact, même nombre de kexts" 'cmp "$T/origine/OC/config.plist" "$T/disk0s1/EFI/OC/config.plist" && [ "$(ls "$KX" | wc -l)" = "$(ls "$T/origine/OC/Kexts" | wc -l)" ]'
bash "$S" install "$T/sauv/kexts" disk0s1 "$T/sauv2" "$U" "$NEWK" >/dev/null
ok "retour en arrière : EFI d'origine" 'diff -r "$T/origine" "$T/disk0s1/EFI"'

# Panne au milieu de l'échange : le 5e mv échoue.
cat > "$T/bin/mv" <<'X'
#!/bin/bash
n=$(( $(cat "$FAKE/n" 2>/dev/null || echo 0) + 1 )); echo $n > "$FAKE/n"
[ $n -eq 6 ] && { echo "panne simulée" >&2; exit 1; }
exec /bin/mv "$@"
X
chmod +x "$T/bin/mv"
bash "$S" install "$NEWK" disk0s1 "$T/sauv3" "$U" "$T/lu/kexts" >/dev/null 2>"$T/err"; code=$?
rm "$T/bin/mv"
ok "panne en plein échange : tout est remis" '[ $code -ne 0 ] && diff -r "$T/origine" "$T/disk0s1/EFI" && [ ! -f "$T/disk0s1.on" ]'
printf '#!/bin/bash\necho "Filesystem 1024-blocks Used Available"\necho "/dev/disk0s1 1 1 500"\n' > "$T/bin/df"; chmod +x "$T/bin/df"
ok "EFI pleine : refus sans rien toucher" '! bash "$S" install "$NEWK" disk0s1 "$T/sauv4" "$U" "$T/lu/kexts" 2>"$T/err" && grep -q "Pas assez" "$T/err" && diff -r "$T/origine" "$T/disk0s1/EFI"'
rm "$T/bin/df"
echo x >> "$KX/NootedRed.kext/Contents/Info.plist"
ok "kext modifié à la main : refus" '! bash "$S" install "$NEWK" disk0s1 "$T/sauv5" "$U" "$T/lu/kexts" 2>"$T/err" && grep -q "NootedRed.kext a changé" "$T/err"'
rm -f "$T"/*.on; rm -rf "$T/disk1s1/EFI/OC"
ok "monter : partition trouvée et laissée montée" '[ "$(bash "$S" mount auto)" = PART=disk0s1 ] && [ -f "$T/disk0s1.on" ]'
ok "monter deux fois : sans effet" '[ "$(bash "$S" mount disk0s1)" = PART=disk0s1 ] && [ -f "$T/disk0s1.on" ]'
bash "$S" scan "$T/lu6" disk0s1 "$U" >/dev/null
ok "lire l'EFI ne démonte pas celle de l'utilisateur" '[ -f "$T/disk0s1.on" ]'
ok "démonter" 'bash "$S" unmount disk0s1 && [ ! -f "$T/disk0s1.on" ]'
ok "numéro de disque périmé : retrouvée" '[ "$(bash "$S" mount disk1s1)" = PART=disk0s1 ] && [ ! -f "$T/disk1s1.on" ]'
exit $bad
