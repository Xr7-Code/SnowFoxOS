#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — CLI: media (download & stream)
#  (v3 logic, v4 design, immersion removed per §1)
# ============================================================

if [[ -n "${_SNOWFOX_CLI_MEDIA_LOADED:-}" ]]; then return 0 2>/dev/null || true; fi
_SNOWFOX_CLI_MEDIA_LOADED=1

DOWNLOAD_DIR="$HOME/Downloads"

# Cookies are read live from the browser profile: SnowFox Browser first,
# then plain Firefox. Without a profile yt-dlp runs without cookies.
_prepare_cookies() {
    COOKIE_OPT=()
    local profile="$HOME/.config/snowfox-browser/profile"
    if [[ -f "$profile/cookies.sqlite" ]]; then
        COOKIE_OPT=(--cookies-from-browser "firefox:$profile")
    elif compgen -G "$HOME/.mozilla/firefox/*/cookies.sqlite" >/dev/null; then
        COOKIE_OPT=(--cookies-from-browser firefox)
    fi
}

# Play one YouTube video (or ytsearch1:) in mpv.
# mpv older than 0.42 (Debian 12) opens the media URLs before YouTube allows
# it and gets HTTP 403. So yt-dlp resolves them here and we wait until
# 'available_at'. If mpv still cannot open them, yt-dlp downloads and pipes.
# Usage: _play_youtube <url> <format> [mpv options...]
_play_youtube() {
    local url="$1" fmt="$2"; shift 2
    local -a info=() media=()
    mapfile -t info < <(yt-dlp --force-ipv4 "${COOKIE_OPT[@]}" --no-playlist -f "$fmt" \
        --print "%(title)s" \
        --print "%(requested_formats.:.available_at|)s %(available_at|)s" \
        --print "%(requested_formats.0.http_headers,http_headers)j" \
        --print urls "$url")
    if (( ${#info[@]} < 4 )); then
        err "yt-dlp could not resolve the video (try: sudo snowfox up)"
        return 1
    fi

    local ready wait_s=0
    ready="$(grep -oE '[0-9]{9,}' <<<"${info[1]}" | sort -n | tail -n1)"
    [[ -n "$ready" ]] && wait_s=$(( ready - $(date +%s) + 1 ))
    if (( wait_s > 0 )); then
        (( wait_s > 30 )) && wait_s=30
        info "waiting ${wait_s}s for YouTube"
        sleep "$wait_s"
    fi

    local ua=""
    [[ "${info[2]}" =~ \"User-Agent\":\ \"([^\"]*)\" ]] && ua="${BASH_REMATCH[1]}"

    media=("${info[3]}")
    [[ -n "${info[4]:-}" ]] && media+=("--audio-file=${info[4]}")
    mpv --ytdl=no --force-media-title="${info[0]}" ${ua:+"--user-agent=$ua"} \
        "$@" "${media[@]}"
    local rc=$?
    (( rc == 2 )) || return "$rc"

    warn "direct stream refused — playing through yt-dlp instead"
    mpv --ytdl=no --force-media-title="${info[0]}" "$@" \
        <(yt-dlp --force-ipv4 "${COOKIE_OPT[@]}" --no-playlist -f "$fmt" \
            --quiet --no-warnings -o - "$url")
}

cmd_fetch() {
    if ! command -v aria2c &>/dev/null; then
        err "aria2c not found. Install: sudo apt install aria2"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    if [[ -z "${1:-}" ]]; then
        err "Usage: snowfox fetch <URL>"
        return "$SNOWFOX_EXIT_ERROR"
    fi

    local URL="$1"
    local OUTDIR="${2:-$DOWNLOAD_DIR}"
    mkdir -p "$OUTDIR"

    header "snowfox fetch"
    row "URL" "$URL"
    row "Destination" "$OUTDIR"
    row "Connections" "16 parallel"
    printf '\n'

    info "Starting download..."
    printf '\n'

    aria2c \
        --max-connection-per-server=16 \
        --split=16 \
        --min-split-size=1M \
        --file-allocation=none \
        --continue=true \
        --summary-interval=1 \
        --console-log-level=warn \
        --dir="$OUTDIR" \
        "$URL"

    if [[ $? -eq 0 ]]; then
        printf '\n'
        ok "Download complete: $OUTDIR"
    else
        printf '\n'
        err "Download failed."
        return "$SNOWFOX_EXIT_ERROR"
    fi
}

cmd_download() {
    if ! command -v yt-dlp &>/dev/null; then
        err "yt-dlp not found. Install: sudo apt install yt-dlp"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    if [[ -z "${1:-}" ]]; then
        err "Usage: snowfox download <URL>"
        return "$SNOWFOX_EXIT_ERROR"
    fi

    local URL="$1"
    _prepare_cookies

    header "snowfox download"
    row "URL" "$URL"

    if [[ ${#COOKIE_OPT[@]} -eq 0 ]]; then
        row "Cookies" "none (public access only)" "$YELLOW"
    else
        row "Cookies" "loaded" "$GREEN"
    fi
    printf '\n'

    echo -e "  ${CYAN}1${RESET}) Video (best quality)"
    echo -e "  ${CYAN}2${RESET}) Audio only (mp3)"
    echo -e "  ${CYAN}3${RESET}) Audio only (opus, smaller)"
    printf '\n'
    read -rp "  Format [1-3]: " FORMAT

    mkdir -p "$DOWNLOAD_DIR"

    local BASE_OPTS=(--force-ipv4 "${COOKIE_OPT[@]}")

    printf '\n'

    case "$FORMAT" in
        1)
            yt-dlp "${BASE_OPTS[@]}" \
                -f "bestvideo+bestaudio/best" \
                --merge-output-format mkv \
                -o "$DOWNLOAD_DIR/%(title)s.%(ext)s" \
                "$URL"
            ;;
        2)
            yt-dlp "${BASE_OPTS[@]}" \
                -x \
                --audio-format mp3 \
                --audio-quality 2 \
                --embed-thumbnail \
                --add-metadata \
                -o "$DOWNLOAD_DIR/%(title)s.%(ext)s" \
                "$URL"
            ;;
        3)
            yt-dlp "${BASE_OPTS[@]}" \
                -x \
                --audio-format opus \
                --embed-thumbnail \
                --add-metadata \
                -o "$DOWNLOAD_DIR/%(title)s.%(ext)s" \
                "$URL"
            ;;
        *)
            err "Invalid selection."
            return "$SNOWFOX_EXIT_ERROR"
            ;;
    esac

    if [[ $? -eq 0 ]]; then
        printf '\n'
        ok "Saved to: $DOWNLOAD_DIR"
    else
        printf '\n'
        err "Download failed. Try: sudo snowfox up"
        return "$SNOWFOX_EXIT_ERROR"
    fi
}

cmd_stream() {
    if ! command -v mpv &>/dev/null; then
        err "mpv not found. Install: sudo apt install mpv"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    if ! command -v yt-dlp &>/dev/null; then
        err "yt-dlp not found. Install: sudo apt install yt-dlp"
        return "$SNOWFOX_EXIT_ERROR"
    fi

    local AUDIO_ONLY=false
    if [[ "${1:-}" == "-a" || "${1:-}" == "--audio" ]]; then
        AUDIO_ONLY=true
        shift
    fi

    local QUERY="$*"
    if [[ -z "$QUERY" ]]; then
        read -rp "  Search (video/music): " QUERY
        [[ -z "$QUERY" ]] && return 0
    fi

    _prepare_cookies

    local URL
    if [[ "$QUERY" =~ ^http ]]; then
        URL="$QUERY"
    else
        header "snowfox stream"
        info "Searching YouTube: $QUERY"

        local -a RESULTS
        mapfile -t RESULTS < <(yt-dlp --force-ipv4 \
            "${COOKIE_OPT[@]}" \
            --print "%(title)s|%(id)s" \
            --flat-playlist "ytsearch5:$QUERY" 2>/dev/null)

        if [[ ${#RESULTS[@]} -eq 0 ]]; then
            err "No results found."
            return "$SNOWFOX_EXIT_ERROR"
        fi

        divider
        for i in "${!RESULTS[@]}"; do
            local title="${RESULTS[$i]%|*}"
            echo -e "  ${CYAN}$((i+1))${RESET}) $title"
        done
        divider
        printf '\n'

        read -rp "  Select [1-${#RESULTS[@]}]: " CHOICE
        [[ -z "$CHOICE" || ! "$CHOICE" =~ ^[0-9]+$ ]] && return 0
        [[ "$CHOICE" -lt 1 || "$CHOICE" -gt "${#RESULTS[@]}" ]] && return 0

        local ID="${RESULTS[$((CHOICE-1))]##*|}"
        if [[ ! "$ID" =~ ^[A-Za-z0-9_-]{11}$ ]]; then
            local TITLE="${RESULTS[$((CHOICE-1))]%|*}"
            URL="ytsearch1:$TITLE"
        else
            URL="https://www.youtube.com/watch?v=$ID"
        fi
    fi

    local -a EXTRA_OPTS=()
    local FORMAT="bestvideo[vcodec^=vp9][height<=1080]+bestaudio/bestvideo[vcodec^=avc1][height<=1080]+bestaudio/best[height<=1080]"
    if $AUDIO_ONLY || [[ -z "${DISPLAY:-}" ]]; then
        $AUDIO_ONLY || info "No graphical session detected — starting in audio-only mode."
        $AUDIO_ONLY && info "Audio-only mode active."
        EXTRA_OPTS=(--no-video)
        FORMAT="bestaudio/best"
    fi

    printf '\n'
    echo -e "  ${ACCENT}${BOLD}mpv controls:${RESET}"
    echo -e "    ${CYAN}Space${RESET}       —  Pause / Play"
    echo -e "    ${CYAN}9 / 0${RESET}       —  Volume down / up"
    echo -e "    ${CYAN}m${RESET}           —  Mute"
    echo -e "    ${CYAN}← / →${RESET}       —  10 seconds back / forward"
    echo -e "    ${CYAN}q${RESET}           —  Quit"
    printf '\n'

    info "Starting stream..."
    local -a CACHE=(--cache=yes --demuxer-max-bytes=150MiB --demuxer-max-back-bytes=75MiB)
    case "$URL" in
        ytsearch1:*|*youtube.com/watch*|*youtube.com/shorts/*|*youtu.be/*)
            _play_youtube "$URL" "$FORMAT" "${CACHE[@]}" "${EXTRA_OPTS[@]}"
            ;;
        *)  # playlists and other sites: mpv's own yt-dlp hook
            mpv --ytdl-raw-options="force-ipv4=" --ytdl-format="$FORMAT" \
                --script-opts=ytdl_hook-ytdl_path=yt-dlp \
                "${CACHE[@]}" "${EXTRA_OPTS[@]}" "$URL"
            ;;
    esac
}
