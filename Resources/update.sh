#!/bin/sh
# Remplace l'appli par la nouvelle version une fois qu'elle a quitté.
#   update.sh <processus> <appli installée> <nouvelle appli> [quietly]
app="$2"; new="$3"; program=Contents/MacOS/EFIKextForkUpdater
[ -d "$app" ] && [ -d "$new" ] || exit 1
tries=0
while kill -0 "$1" 2>/dev/null; do
    tries=$((tries + 1)); [ "$tries" -lt 150 ] || exit 1
    sleep 0.2
done
# Une version qui ne démarre pas n'est jamais installée.
if "$new/$program" --version </dev/null >/dev/null 2>&1; then
    rm -rf "${app:?}.old"
    if mv "$app" "$app.old"; then
        if mv "$new" "$app"; then rm -rf "${app:?}.old"; else mv "$app.old" "$app"; fi
    fi
fi
if [ "${4:-}" = quietly ]; then open -g "$app" --args --quietly; else open "$app"; fi
