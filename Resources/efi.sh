#!/bin/bash
# Seule partie de EFIKextForkUpdater lancée en administrateur.
#   scan    <sortie> <partition|auto> <uid>     lit l'EFI
#   install <nouveaux> <partition> <sauvegarde> <uid> <lecture>   remplace des kexts déjà présents
#   opencore <nouveaux> <partition> <sauvegarde> <uid> <lecture>  remplace des fichiers d'OpenCore déjà présents, config.plist compris
#   mount   <partition|auto>     monte l'EFI et la laisse montée
#   unmount <partition>          la démonte
set -eu
export LC_ALL=C COPYFILE_DISABLE=1
OC_GUID=4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102
if [ "$(uname)" = Darwin ]; then CP="cp -RX"; else CP="cp -R"; fi
PART="" MNT="" MOUNTED="" SWAPPED="" ADDED="" KX="" NEW="" OLD=""

die() { echo "$*" >&2; exit 1; }
mount_point() { diskutil info "$1" | sed -n 's/^ *Mount Point: *//p' | head -n 1; }
attach() {
    PART="$1"; MOUNTED=""
    MNT="$(mount_point "$PART")"
    if [ -z "$MNT" ]; then
        diskutil mount "$PART" >/dev/null || return 1
        MOUNTED=1
        MNT="$(mount_point "$PART")"
    fi
    [ -n "$MNT" ]
}
detach() {
    if [ -n "$MOUNTED" ]; then sync
        # Spotlight peut la retenir un instant : ne pas la laisser montée pour autant.
        for _ in 1 2 3; do diskutil unmount "$PART" >/dev/null 2>&1 && break; sleep 1; done
    fi
    MOUNTED=""
}
has_oc() { [ -f "$MNT/EFI/OC/config.plist" ] && [ -d "$MNT/EFI/OC/Kexts" ]; }

# La partition qui a vraiment démarré ce Mac, sinon la seule partition EFI interne avec OpenCore.
find_part() {
    local uuid id found="" count=0
    uuid="$(nvram "$OC_GUID:boot-path" 2>/dev/null | sed -nE 's/.*HD\([0-9]+,GPT,([0-9A-Fa-f-]{36}).*/\1/p' || true)"
    if [ -n "$uuid" ]; then
        id="$(diskutil info "$uuid" 2>/dev/null | sed -n 's/^ *Device Identifier: *//p' || true)"
        if [ -n "$id" ] && attach "$id"; then
            if has_oc; then detach; echo "$id"; return 0; fi
            detach
        fi
    fi
    for id in $(diskutil list internal physical | awk '$2 == "EFI" && $NF ~ /^disk/ { print $NF }'); do
        if attach "$id"; then
            if has_oc; then found="$found $id"; count=$((count + 1)); fi
            detach
        fi
    done
    [ "$count" -gt 0 ] || die "Aucune partition EFI interne avec OpenCore.|No internal EFI partition with OpenCore."
    [ "$count" -eq 1 ] || die "CHOIX:$found"
    echo $found
}

rollback() {
    local status=$?
    trap - EXIT
    set +e
    if [ "$status" -ne 0 ] && [ -n "$SWAPPED" ]; then
        printf '%s' "$SWAPPED" | while IFS= read -r name; do
            if [ -e "$OLD/$name" ]; then
                rm -rf "${KX:?}/${name:?}"
                mv "$OLD/$name" "$KX/$name"
            elif printf '%s' "$ADDED" | grep -Fxq -- "$name"; then
                rm -f "${KX:?}/${name:?}"
            fi
        done
        echo "Les anciens fichiers ont été remis en place.|The previous files were put back." >&2
    fi
    if [ -n "$NEW" ]; then rm -rf "${NEW:?}"; fi
    detach
    exit "$status"
}

case "${1:-}" in
mount)
    WANT="$2"
    # Les numéros de disque changent d'un démarrage à l'autre : une partition sans OpenCore est cherchée de nouveau.
    if [ "$WANT" = auto ] || ! attach "$WANT" || ! has_oc; then
        detach
        WANT="$(find_part)"
        attach "$WANT" || die "Impossible de monter $WANT.|Could not mount $WANT."
    fi
    echo "PART=$PART"
    ;;
unmount)
    diskutil unmount "$2" >/dev/null 2>&1 ||
        die "L'EFI est utilisée : ferme les fichiers et les fenêtres ouverts dessus, puis réessaie.|The EFI is in use: close its files and windows, then try again."
    ;;
scan)
    OUT="$2"; WANT="$3"; OWNER="$4"
    if [ "$WANT" = auto ]; then WANT="$(find_part)"; fi
    trap rollback EXIT
    attach "$WANT" || die "Impossible de monter $WANT.|Could not mount $WANT."
    has_oc || die "Pas d'OpenCore sur $WANT.|No OpenCore on $WANT."
    mkdir -p "$OUT/kexts"
    cp "$MNT/EFI/OC/config.plist" "$OUT/config.plist"
    for k in "$MNT/EFI/OC/Kexts"/*.kext; do
        if [ -d "$k" ]; then $CP "$k" "$OUT/kexts/"; fi
    done
    # OpenCore et ses modules, sans les sons ni les ACPI.
    mkdir -p "$OUT/EFI/BOOT" "$OUT/EFI/OC/Resources"
    for f in "$MNT/EFI/BOOT"/*.[eE][fF][iI]; do if [ -f "$f" ]; then cp "$f" "$OUT/EFI/BOOT/"; fi; done
    for f in OpenCore.efi config.plist; do if [ -f "$MNT/EFI/OC/$f" ]; then cp "$MNT/EFI/OC/$f" "$OUT/EFI/OC/"; fi; done
    for d in Drivers Tools; do if [ -d "$MNT/EFI/OC/$d" ]; then $CP "$MNT/EFI/OC/$d" "$OUT/EFI/OC/"; fi; done
    for d in Image Font Label; do if [ -d "$MNT/EFI/OC/Resources/$d" ]; then $CP "$MNT/EFI/OC/Resources/$d" "$OUT/EFI/OC/Resources/"; fi; done
    chown -R "$OWNER" "$OUT"
    # Le dossier des sauvegardes a été créé par root : sans ça, l'utilisateur ne peut rien y supprimer.
    SAVED="$(dirname "$OUT")/Backups"
    if [ -d "$SAVED" ] && [ ! -L "$SAVED" ]; then chown -RP "$OWNER" "$SAVED" 2>/dev/null || true; fi
    echo "PART=$PART"
    ;;
opencore)
    STAGE="$2"; BACKUP="$4"; OWNER="$5"; SEEN="$6"
    trap rollback EXIT
    attach "$3" || die "Impossible de monter $3.|Could not mount $3."
    has_oc || die "Pas d'OpenCore sur $3.|No OpenCore on $3."
    KX="$MNT/EFI"; NEW="$MNT/EFIKextForkUpdater/nouveau"; OLD="$MNT/EFIKextForkUpdater/opencore-precedent"
    LIST="$(cd "$STAGE" && find . -type f ! -name '._*' ! -name .DS_Store | sed 's|^\./||' | sort)"
    [ -n "$LIST" ] || die "Rien à installer.|Nothing to install."

    # 1. L'EFI est celle qui a été lue et vérifiée.
    #    Seules des images du sélecteur peuvent être ajoutées : un nouvel OpenCanopy peut en exiger.
    while IFS= read -r f; do
        [ -s "$STAGE/$f" ] || die "$f est vide.|$f is empty."
        if [ ! -e "$KX/$f" ] && [ ! -e "$SEEN/$f" ]; then
            case "$f" in OC/Resources/Image/*|OC/Resources/Label/*) ADDED="$ADDED$f
"; continue ;; esac
        fi
        [ -f "$KX/$f" ] || die "$f n'est plus dans l'EFI.|$f is no longer in the EFI."
        cmp -s "$SEEN/$f" "$KX/$f" || die "$f a changé depuis la dernière lecture : clique sur Vérifier.|$f changed since the last read: click Check now."
    done <<< "$LIST"

    # 2. Sauvegarde de tout OpenCore sur le disque, relue.
    mkdir -p "$BACKUP/EFI" "$BACKUP/opencore"
    for d in OC BOOT; do
        if [ -d "$KX/$d" ]; then
            $CP "$KX/$d" "$BACKUP/EFI/$d"
            diff -r "$KX/$d" "$BACKUP/EFI/$d" >/dev/null || die "La sauvegarde de EFI/$d est incomplète.|The backup of EFI/$d is incomplete."
        fi
    done
    while IFS= read -r f; do
        if [ -f "$KX/$f" ]; then mkdir -p "$BACKUP/opencore/$(dirname "$f")"; cp "$KX/$f" "$BACKUP/opencore/$f"; fi
    done <<< "$LIST"
    chown -R "$OWNER" "$BACKUP"; chmod -R go-rwx "$BACKUP"

    # 3. Copie à côté des fichiers actuels, relue. Rien n'a encore changé à ce stade.
    rm -rf "${NEW:?}" "${OLD:?}"
    need=$(( $(du -sk "$STAGE" | awk '{ print $1 }') + 1024 ))
    room="$(df -k "$MNT" | awk 'NR == 2 { print $4 }')"
    [ "$room" -ge "$need" ] || die "Pas assez de place sur l'EFI : $((need / 1024)) Mo nécessaires, $((room / 1024)) Mo libres.|Not enough room on the EFI: $((need / 1024)) MB needed, $((room / 1024)) MB free."
    while IFS= read -r f; do
        mkdir -p "$NEW/$(dirname "$f")" "$OLD/$(dirname "$f")"
        cp "$STAGE/$f" "$NEW/$f"
        cmp -s "$STAGE/$f" "$NEW/$f" || die "La copie sur l'EFI est incomplète.|The copy to the EFI is incomplete."
    done <<< "$LIST"
    sync

    # 4. Échange par renommage. En cas d'erreur, rollback remet tout.
    while IFS= read -r f; do
        SWAPPED="$SWAPPED$f
"
        if [ -e "$KX/$f" ]; then mv "$KX/$f" "$OLD/$f"; else mkdir -p "$KX/$(dirname "$f")"; fi
        mv "$NEW/$f" "$KX/$f"
    done <<< "$LIST"
    while IFS= read -r f; do
        cmp -s "$STAGE/$f" "$KX/$f" || die "Vérification finale échouée.|The final check failed."
    done <<< "$LIST"
    SWAPPED=""
    echo "PART=$PART"
    ;;
install)
    STAGE="$2"; BACKUP="$4"; OWNER="$5"; SEEN="$6"
    trap rollback EXIT
    attach "$3" || die "Impossible de monter $3.|Could not mount $3."
    has_oc || die "Pas d'OpenCore sur $3.|No OpenCore on $3."
    KX="$MNT/EFI/OC/Kexts"; CONFIG="$MNT/EFI/OC/config.plist"
    NEW="$MNT/EFIKextForkUpdater/nouveau"; OLD="$MNT/EFIKextForkUpdater/precedent"
    before="$(shasum -a 256 < "$CONFIG")"

    # 1. Sauvegarde sur le disque, relue.
    mkdir -p "$BACKUP/kexts"
    for k in "$STAGE"/*.kext; do
        name="$(basename "$k")"
        [ -d "$KX/$name" ] || die "$name n'est plus dans l'EFI.|$name is no longer in the EFI."
        # L'EFI a pu être modifiée à la main depuis la dernière lecture.
        diff -r "$SEEN/$name" "$KX/$name" >/dev/null ||
            die "$name a changé depuis la dernière lecture : clique sur Vérifier.|$name changed since the last read: click Check now."
        $CP "$KX/$name" "$BACKUP/kexts/$name"
        diff -r "$KX/$name" "$BACKUP/kexts/$name" >/dev/null || die "La sauvegarde de $name est incomplète.|The backup of $name is incomplete."
    done
    cp "$CONFIG" "$BACKUP/config.plist"
    chown -R "$OWNER" "$BACKUP"; chmod -R go-rwx "$BACKUP"

    # 2. Copie à côté des kexts actuels, relue. Rien n'a encore changé à ce stade.
    rm -rf "${NEW:?}"
    need=$(( $(du -sk "$STAGE" | awk '{ print $1 }') + 1024 ))
    available() { df -k "$MNT" | awk 'NR == 2 { print $4 }'; }
    if [ "$(available)" -lt "$need" ]; then rm -rf "${OLD:?}"; fi
    [ "$(available)" -ge "$need" ] || die "Pas assez de place sur l'EFI : $((need / 1024)) Mo nécessaires, $(( $(available) / 1024 )) Mo libres.|Not enough room on the EFI: $((need / 1024)) MB needed, $(( $(available) / 1024 )) MB free."
    mkdir -p "$NEW" "$OLD"
    for k in "$STAGE"/*.kext; do $CP "$k" "$NEW/"; done
    diff -r "$STAGE" "$NEW" >/dev/null || die "La copie sur l'EFI est incomplète.|The copy to the EFI is incomplete."

    # 3. Échange par renommage. En cas d'erreur, rollback remet tout.
    for k in "$STAGE"/*.kext; do
        name="$(basename "$k")"
        rm -rf "${OLD:?}/${name:?}"
        SWAPPED="$SWAPPED$name
"
        mv "$KX/$name" "$OLD/$name"
        mv "$NEW/$name" "$KX/$name"
    done
    for k in "$STAGE"/*.kext; do
        diff -r "$k" "$KX/$(basename "$k")" >/dev/null || die "Vérification finale échouée.|The final check failed."
    done
    [ "$before" = "$(shasum -a 256 < "$CONFIG")" ] || die "config.plist a changé pendant l'installation.|config.plist changed during the installation."
    SWAPPED=""
    echo "PART=$PART"
    ;;
*) die "usage: efi.sh scan|install|mount|unmount" ;;
esac
