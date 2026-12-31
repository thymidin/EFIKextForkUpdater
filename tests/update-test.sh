#!/bin/bash
# Essaie update.sh avec de fausses applis.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"; T="$(mktemp -d)"; bad=0
export T; mkdir "$T/bin"; printf '#!/bin/sh\necho "$@" > "$T/open"\n' > "$T/bin/open"; chmod +x "$T/bin/open"; export PATH="$T/bin:$PATH"
app() { mkdir -p "$1/Contents/MacOS"; printf '#!/bin/sh\n%s\n' "$3" > "$1/Contents/MacOS/EFIKextForkUpdater"; chmod +x "$1/Contents/MacOS/EFIKextForkUpdater"; echo "$2" > "$1/v"; }
ok() { if eval "$2"; then echo "ok    $1"; else echo "ÉCHEC $1"; bad=1; fi; }
app "$T/A.app" 1 "exit 0"; app "$T/new/A.app" 2 "exit 0"
sleep 1 & sh "$HERE/Resources/update.sh" $! "$T/A.app" "$T/new/A.app" quietly
ok "nouvelle version installée, relancée sans fenêtre" '[ "$(cat "$T/A.app/v")" = 2 ] && grep -q -- "--quietly" "$T/open" && [ ! -e "$T/A.app.old" ]'
app "$T/bad/A.app" 3 "exit 1"
sleep 0 & P=$!; wait; sh "$HERE/Resources/update.sh" $P "$T/A.app" "$T/bad/A.app" ""
ok "version qui ne démarre pas : l'ancienne reste" '[ "$(cat "$T/A.app/v")" = 2 ] && ! grep -q -- "--quietly" "$T/open"'
exit $bad
