#!/usr/bin/env bash
# Brand the text installer: rename "Debian" in the template texts and add the
# SnowFoxOS questions. A second cpio archive is appended to the initrd; the
# kernel unpacks it over the original, which stays byte-identical.
# Usage: patch-initrd.sh <initrd.gz> <dir with installer/di files>
set -euo pipefail

INITRD="$(realpath "$1")"
DI="$(realpath "$2")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/orig" "$WORK/add"

# device nodes cannot be created without root: ignore those errors
(cd "$WORK/orig" && zcat "$INITRD" | cpio -idm --quiet 2>/dev/null) || true

found=0
while IFS= read -r -d '' f; do
    rel="${f#"$WORK/orig/"}"
    mkdir -p "$WORK/add/$(dirname "$rel")"
    # Only translated texts (Description lines and their continuations).
    # Template names, defaults and values stay untouched.
    awk '/^Description/{d=1; sub(/^[^:]*:/, "&\001")}
         /^[^ ]/ && !/^Description/{d=0}
         d { gsub(/Debian GNU\/Linux/, "SnowFoxOS"); gsub(/Debian/, "SnowFoxOS") }
         { sub(/\001/, ""); print }' "$f" > "$WORK/add/$rel"
    if cmp -s "$f" "$WORK/add/$rel"; then
        rm "$WORK/add/$rel"
    else
        found=$((found + 1))
    fi
done < <(find "$WORK/orig" -type f \( -name templates.dat -o -name '*.templates' \) -print0)
(( found > 0 )) || { echo "patch-initrd: no template texts with 'Debian' found" >&2; exit 1; }

install -D -m 0755 "$DI/06snowfox-questions" \
    "$WORK/add/usr/lib/finish-install.d/06snowfox-questions"
install -D -m 0644 "$DI/snowfox.templates" \
    "$WORK/add/usr/share/snowfox/snowfox.templates"

(cd "$WORK/add" && find . -mindepth 1 | cpio -o -H newc -R 0:0 --quiet | gzip -9) >> "$INITRD"
echo "patch-initrd: $found template file(s) rebranded, questions added"
