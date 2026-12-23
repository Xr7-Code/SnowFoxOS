#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — CLI: desktop
#  auto / layout / web
# ============================================================

if [[ -n "${_SNOWFOX_CLI_DESKTOP_LOADED:-}" ]]; then return 0 2>/dev/null || true; fi
_SNOWFOX_CLI_DESKTOP_LOADED=1

cmd_start() {
    local action="${1:-list}"
    local name="${2:-}"
    local autostart_dir="$HOME/.config/autostart"

    case "$action" in
        list)
            header "snowfox auto"
            if [[ -d "$autostart_dir" ]]; then
                local f
                for f in "$autostart_dir"/*.desktop; do
                    [[ -e "$f" ]] || continue
                    row "$(basename "$f" .desktop)" "enabled"
                done
            else
                info "no autostart entries"
            fi
            ;;
        enable)
            [[ -z "$name" ]] && { err "usage: snowfox auto enable <name>"; return "$SNOWFOX_EXIT_ERROR"; }
            mkdir -p "$autostart_dir"
            ln -sf "/usr/share/applications/${name}.desktop" "$autostart_dir/${name}.desktop"
            ok "enabled: $name"
            ;;
        disable)
            [[ -z "$name" ]] && { err "usage: snowfox auto disable <name>"; return "$SNOWFOX_EXIT_ERROR"; }
            rm -f "$autostart_dir/${name}.desktop"
            ok "disabled: $name"
            ;;
        *) err "usage: snowfox auto <list|enable|disable>"; return "$SNOWFOX_EXIT_ERROR" ;;
    esac
}

cmd_layout() {
    local mode="${1:-}"
    case "$mode" in
        tiling)   i3-msg 'workspace_layout default' >/dev/null && ok "layout: tiling" ;;
        floating) i3-msg 'workspace_layout stacking' >/dev/null && ok "layout: floating" ;;
        ""|show)
            header "snowfox layout"
            if i3-msg -t get_tree 2>/dev/null | grep -q '"layout":"stacked"'; then
                row "layout" "floating"
            else
                row "layout" "tiling"
            fi
            ;;
        *) err "usage: snowfox layout <tiling|floating>"; return "$SNOWFOX_EXIT_ERROR" ;;
    esac
}

# snowfox app: SnowFox Browser web apps (always --app mode).
#   add <name> <url> | list | open <name> | remove <name>
# Short forms: 'app <name> <url>' adds, 'app <name>' opens.
cmd_app() {
    local sub="${1:-list}"
    case "$sub" in
        list|ls)   cmd_webapp list ;;
        add)       _app_add "${2:-}" "${3:-}" ;;
        open)      cmd_webapp open "${2:-}" ;;
        remove|rm) cmd_webapp remove "${2:-}" ;;
        *)
            if [[ -n "${2:-}" ]]; then
                _app_add "$sub" "$2"
            else
                cmd_webapp open "$sub"
            fi
            ;;
    esac
}

# Fetches the site's own icon (no third-party favicon service) and puts it into
# the menu entry. Runs in the background; without an icon the default stays.
_webapp_favicon() {
    local name="$1" url="$2"
    command -v python3 >/dev/null 2>&1 || return 0
    local script
    script="$(cat <<'PY'
import os, re, sys, urllib.parse, urllib.request
from html.parser import HTMLParser

url, desktop, base = sys.argv[1:4]

def get(u, limit=2_000_000):
    if urllib.parse.urlsplit(u).scheme not in ("http", "https"):
        raise ValueError(u)
    req = urllib.request.Request(u, headers={"User-Agent": "Mozilla/5.0 (X11; Linux x86_64) SnowFox"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return r.read(limit), r.geturl()

class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.icons = []
    def handle_starttag(self, tag, attrs):
        a = {k: v or "" for k, v in attrs}
        rel = a.get("rel", "").lower().split()
        if tag != "link" or not a.get("href") or not ({"icon", "apple-touch-icon"} & set(rel)):
            return
        size = max([int(n) for n in re.findall(r"(\d+)x", a.get("sizes", "").lower())] or [0])
        if "apple-touch-icon" in rel:
            size = size or 180
        if a["href"].split("?")[0].endswith(".svg"):
            size = 150
        self.icons.append((size, a["href"]))

def kind(d):
    if d.startswith(b"\x89PNG"): return "png"
    if d.startswith(b"\x00\x00\x01\x00"): return "ico"
    if d.startswith(b"\xff\xd8\xff"): return "jpg"
    if d.startswith(b"GIF8"): return "gif"
    if b"<svg" in d[:1000] and b"<html" not in d[:1000].lower(): return "svg"

candidates = []
try:
    page, final = get(url)
    p = Links()
    p.feed(page.decode("utf-8", "replace"))
    candidates = [urllib.parse.urljoin(final, h) for _, h in sorted(p.icons, key=lambda i: -i[0])]
except Exception:
    pass
candidates.append(urllib.parse.urljoin(url, "/favicon.ico"))

for c in candidates:
    try:
        data, _ = get(c)
    except Exception:
        continue
    ext = kind(data)
    if not ext or not os.path.isfile(desktop):
        continue
    os.makedirs(os.path.dirname(base), exist_ok=True)
    icon = base + "." + ext
    with open(icon, "wb") as f:
        f.write(data)
    with open(desktop) as f:
        text = f.read()
    with open(desktop, "w") as f:
        f.write(re.sub(r"(?m)^Icon=.*$", lambda m: "Icon=" + icon, text))
    break
PY
)"
    setsid -f python3 -I -c "$script" "$url" \
        "$HOME/.local/share/applications/snowfox-web-${name}.desktop" \
        "$HOME/.local/share/snowfox/webapp-icons/${name}" </dev/null >/dev/null 2>&1
}

_app_add() {
    local name="$1" url="$2"
    if [[ -z "$name" || -z "$url" ]]; then
        err "usage: snowfox app add <name> <url>"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    [[ "$url" == *://* ]] || url="https://$url"
    cmd_webapp add "$name" "$url" --app || return
    info "start it from rofi ($name) or with: snowfox app open $name"
}

# Profile id the browser derives from the URL (host name) for 'snowfox-browser --app'.
_webapp_id() {
    local n="${1#*://}" id
    n="${n%%[/?#]*}"
    id="$(printf '%s' "$n" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9._-' '-')"
    case "$id" in ""|.*) id="app-$id" ;; esac
    printf '%s\n' "$id"
}

# Give a web app profile the same theme overrides as the main browser profile.
_webapp_theme() {
    local id="$1" base="$HOME/.config/snowfox-browser"
    local f
    for f in user-overrides.js chrome/userChrome-overrides.css chrome/userContent-overrides.css; do
        [[ -f "$base/profile/$f" ]] || continue
        mkdir -p "$base/apps/$id/chrome"
        cp "$base/profile/$f" "$base/apps/$id/$f"
    done
}

cmd_webapp() {
    # --app (alias --web-app) may stand anywhere: SnowFox Browser web app mode
    local app_mode=false a
    local -a args=()
    for a in "$@"; do
        case "$a" in
            --app|--web-app) app_mode=true ;;
            *) args+=("$a") ;;
        esac
    done
    set -- "${args[@]}"

    local sub="${1:-}"
    local arg="${2:-}"
    local WEBAPP_DIR="$HOME/.local/share/applications"
    local WEBAPP_DATA="$HOME/.config/snowfox/webapps"

    # Browser automatisch erkennen
    local browser=firefox-esr
    command -v snowfox-browser >/dev/null 2>&1 && browser=snowfox-browser

    case "$sub" in
        ""|list)
            header "snowfox web"
            mkdir -p "$WEBAPP_DATA"
            [[ -z "$(ls -A "$WEBAPP_DATA" 2>/dev/null)" ]] && {
                info "no webapps registered"
                return 0
            }

            local f
            for f in "$WEBAPP_DATA"/*.url; do
                [[ -e "$f" ]] || continue
                local n tag=""
                n="$(basename "$f" .url)"
                [[ -f "$WEBAPP_DATA/$n.app" ]] && tag="  [app]"
                row "$n" "$(cat "$f")$tag"
            done
            ;;

        add)
            [[ -z "$arg" ]] && {
                err "usage: snowfox web add <name> [url] [--app]"
                return "$SNOWFOX_EXIT_ERROR"
            }

            local name="$arg"
            local url="${3:-}"

            if [[ -z "$url" ]]; then
                read -rp "  URL: " url
            fi

            [[ -z "$url" ]] && {
                err "no URL"
                return "$SNOWFOX_EXIT_ERROR"
            }

            if [[ ! "$name" =~ ^[a-zA-Z0-9._-]+$ ]]; then
                err "invalid webapp name: '$name' (allowed: letters, digits, ., _, -)"
                return "$SNOWFOX_EXIT_ERROR"
            fi

            local url_re='^https?://[A-Za-z0-9._~:/?#@!$&()*+,;=%-]+$'

            if [[ ! "$url" =~ $url_re ]]; then
                err "invalid URL: '$url' (http/https, no whitespace or quotes)"
                return "$SNOWFOX_EXIT_ERROR"
            fi

            if $app_mode && ! "$browser" --help 2>/dev/null | grep -q -- '--app URL'; then
                err "--app needs SnowFox Browser 1.0.2 or newer (run: sudo snowfox up)"
                return "$SNOWFOX_EXIT_ERROR"
            fi

            mkdir -p "$WEBAPP_DATA" "$WEBAPP_DIR"
            rm -f "$WEBAPP_DATA/${name}.app"

            echo "$url" > "$WEBAPP_DATA/${name}.url"

            cat > "$WEBAPP_DIR/snowfox-web-${name}.desktop" <<EOF
[Desktop Entry]
Name=${name}
Comment=SnowFox WebApp
Exec=${browser} --kiosk ${url}
Icon=web-browser
Type=Application
Categories=Network;WebBrowser;
StartupNotify=true
EOF

            # App mode: the menu entry starts the browser itself. In Exec the
            # URL is quoted, with '$' and '%' escaped as the desktop spec wants.
            if $app_mode; then
                : > "$WEBAPP_DATA/${name}.app"
                local id
                id="$(_webapp_id "$url")"
                local q="${url//\$/\\\\\$}"
                q="${q//%/%%}"
                # sed replacement text: keep backslashes, '&' and '|' literal
                q="${q//\\/\\\\}"; q="${q//&/\\&}"; q="${q//|/\\|}"
                sed -i -e "s|^Exec=.*|Exec=${browser} --app \"${q}\"|" \
                    -e "s|^Icon=.*|Icon=snowfox-browser|" \
                    "$WEBAPP_DIR/snowfox-web-${name}.desktop"
                echo "StartupWMClass=snowfox-app-${id}" >> "$WEBAPP_DIR/snowfox-web-${name}.desktop"
                _webapp_theme "$id"
            fi

            _webapp_favicon "$name" "$url"

            ok "webapp added: $name"
            ;;

        open)
            [[ -z "$arg" ]] && {
                err "usage: snowfox web open <name>"
                return "$SNOWFOX_EXIT_ERROR"
            }

            local url
            url=$(cat "$WEBAPP_DATA/${arg}.url" 2>/dev/null || true)

            [[ -z "$url" ]] && {
                err "unknown webapp: $arg"
                return "$SNOWFOX_EXIT_ERROR"
            }

            if [[ -f "$WEBAPP_DATA/${arg}.app" ]]; then
                _webapp_theme "$(_webapp_id "$url")"
                setsid -f "$browser" --app "$url" >/dev/null 2>&1
            else
                "$browser" --kiosk "$url" &
            fi
            ;;

        remove)
            [[ -z "$arg" ]] && {
                err "usage: snowfox web remove <name>"
                return "$SNOWFOX_EXIT_ERROR"
            }

            rm -f "$WEBAPP_DATA/${arg}.url" "$WEBAPP_DATA/${arg}.app"
            rm -f "$WEBAPP_DIR/snowfox-web-${arg}.desktop"
            [[ "$arg" =~ ^[a-zA-Z0-9._-]+$ ]] \
                && rm -f "$HOME/.local/share/snowfox/webapp-icons/${arg}".{png,ico,jpg,gif,svg}

            ok "webapp removed: $arg"
            ;;

        *)
            err "usage: snowfox web <add|list|open|remove> [--app]"
            return "$SNOWFOX_EXIT_ERROR"
            ;;
    esac
}
