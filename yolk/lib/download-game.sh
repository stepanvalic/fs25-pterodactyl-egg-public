#!/bin/bash
# Automatic, license-gated download of the FS25 installer (+ DLCs) from the
# OFFICIAL GIANTS download portal, using the operator's own serial.
#
# Expects (exported by start.sh): INSTALLER_DIR, DLC_DIR, GAME_SERIAL.
#
# How it works (it mirrors exactly what a human does in the browser):
#   1. POST the serial to https://eshop.giants-software.com/downloads.php
#      (form field `activationKey`). A VALID serial makes the portal return a
#      page containing official CDN download links; an invalid/empty serial
#      returns just the "Please enter your key" form (no links).
#   2. Scrape the official CDN link for the base game (*_ESD.img) and DLCs
#      (*.exe) out of that response.
#   3. Download them from the GIANTS CDN (resumable) with the required Referer.
#
# POLICY / COMPLIANCE: This downloads NOTHING without a valid serial. We never
# hardcode a CDN URL and never bypass the serial gate — the serial must be
# accepted by the GIANTS portal or we abort. We host/redistribute nothing; we
# only automate the operator fetching their OWN licensed copy from GIANTS'
# official servers. Keep it that way: do not add fallback URLs that skip the
# portal's serial check.
set -uo pipefail

# --dlc-only: skip the base game entirely and just fetch DLC installers. Used on
# every boot of an already-installed server so newly bought DLCs turn up without
# anyone having to upload an .exe by hand.
DLC_ONLY=0
[ "${1:-}" = "--dlc-only" ] && DLC_ONLY=1
POLICY="${INSTALLER_POLICY:-current}"
case "$POLICY" in current|latest) ;; *) echo 'Invalid INSTALLER_POLICY'; exit 1 ;; esac
REQUEST_ID=$(printf '%s' "${INSTALLER_REFRESH_ID:-initial}" | sha256sum | cut -d ' ' -f 1)

PORTAL="https://eshop.giants-software.com/downloads.php"
# The CDN gates downloads on this Referer; it is also the legit portal page.
REFERER="$PORTAL"
UA="Mozilla/5.0 (fs25-egg)"

log()  { echo -e "\e[36m[fs25/download]\e[0m $*"; }
warn() { echo -e "\e[33m[fs25/download] WARN:\e[0m $*"; }
err()  { echo -e "\e[31m[fs25/download] ERROR:\e[0m $*"; }

# Honour an opt-out (default: enabled).
case "${AUTO_DOWNLOAD:-false}" in
    0|false|no|off) log "Auto-download disabled. Skipping."; exit 0 ;;
esac

# If the operator already uploaded an installer, respect it and don't download.
# (Irrelevant in --dlc-only mode: the base game is not the point there.)
if [ "$POLICY" = current ] && [ "$DLC_ONLY" -eq 0 ] && [ -f "${INSTALLER_DIR}/selected-installer" ]; then
    log "Keeping selected local installer release."
    exit 0
fi
if [ "$DLC_ONLY" -eq 0 ] && [ "$POLICY" = current ] && find "${INSTALLER_DIR}" -maxdepth 1 -type f \
   \( -name FarmingSimulator2025.exe -o -name Setup.exe -o -name 'FarmingSimulator25_*_ESD.img' -o -name 'FarmingSimulator25_*.zip' \) \
   -print -quit | grep -q .; then
    log "An installer is already present in ${INSTALLER_DIR}/ — skipping download."
    exit 0
fi

# In --dlc-only mode this runs on every boot, so it must never be able to stop a
# server from starting: any problem below is a warning and a clean exit 0.
if [ "$DLC_ONLY" -eq 1 ] && [ "$POLICY" = current ]; then
    case "${DOWNLOAD_DLC:-false}" in
        0|false|no|off) log "DLC download disabled."; exit 0 ;;
    esac
fi

mkdir -p "$INSTALLER_DIR" "$DLC_DIR"

# ---- 1. Ask the portal for the download links --------------------------------
# Build the POST body in a private temp file so the serial never appears in the
# process list (`ps`) or in any log. Serials are URL-safe ([A-Z0-9-]).
STATE_DIR="${DATA_DIR:-/home/container/data}/.download-state"
[ "$POLICY" = latest ] && STATE_DIR="${STATE_DIR}/refresh-${REQUEST_ID}"
mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"
if [ -f "$STATE_DIR/base-complete" ] && [ "${DOWNLOAD_DLC:-false}" = false ]; then
    log "Installer refresh already completed. No portal or CDN request."
    exit 0
fi
PORTAL_HTML="$STATE_DIR/portal.html"
BODY="$(mktemp)"
chmod 600 "$BODY"
cleanup() { rm -f "$BODY"; }
trap cleanup EXIT

printf 'activationKey=%s&foobar=DOWNLOAD' "${GAME_SERIAL}" > "$BODY"

if [ ! -f "$STATE_DIR/complete" ]; then
    if [ -z "${GAME_SERIAL:-}" ]; then
        err "Set GAME_SERIAL for the first portal request, or upload installer manually."
        exit 1
    fi
    # Atomic persistent guard: even a failed/interrupted POST must not be repeated.
    if ! mkdir "$STATE_DIR/requested" 2>/dev/null; then
        err "Portal already requested; cached response incomplete. Upload installer manually."
        exit 1
    fi
    log "Requesting download links once from the GIANTS portal..."
    (umask 077; touch "$PORTAL_HTML")
    if ! curl -fsS --connect-timeout 20 --max-time 120 -A "$UA" --data "@${BODY}" "$PORTAL" -o "$PORTAL_HTML"; then
        err "Portal request failed. Automatic retry blocked; upload installer manually."
        exit 1
    fi
    touch "$STATE_DIR/complete"
else
    log "Using cached portal response; no additional key submission."
fi
rm -f "$BODY"   # serial no longer needed; drop it early

# ---- 2. Scrape the official CDN links ----------------------------------------
# Base game: the Windows disc image (*_ESD.img). (*.dmg is the macOS build.)
IMG_URL=$(grep -ioE 'https://cdn[0-9]*\.giants-software\.com/[^"]+_ESD\.img' "$PORTAL_HTML" | head -n1)

# Current GIANTS pages use a POST form instead of embedding a CDN link. Submit
# the Windows IMG form once, save the redirect, and reuse it for resumed transfers.
if [ -z "$IMG_URL" ] && [ -f "$STATE_DIR/image-url" ]; then
    IMG_URL=$(cat "$STATE_DIR/image-url")
fi
if [ -z "$IMG_URL" ] && grep -q 'download-primary-form' "$PORTAL_HTML"; then
    if [ "$DLC_ONLY" -eq 1 ]; then
        warn "The current portal DLC forms are not supported; upload DLC installers manually."
        exit 0
    fi
    FORM_BODY="$(mktemp)"
    HEADERS="$(mktemp)"
    chmod 600 "$FORM_BODY" "$HEADERS"
    if ! node "$(dirname "$0")/portal-form.mjs" "$PORTAL_HTML" "$FORM_BODY"; then
        rm -f "$FORM_BODY" "$HEADERS"
        err "Could not identify the Windows IMG download form."
        exit 1
    fi
    if ! mkdir "$STATE_DIR/download-requested" 2>/dev/null; then
        rm -f "$FORM_BODY" "$HEADERS"
        err "Download form was already submitted without a saved redirect; no automatic retry."
        exit 1
    fi
    log "Requesting the Windows installer from the GIANTS download form once..."
    if ! curl -fsS --connect-timeout 20 --max-time 120 --max-filesize 1048576 \
        -A "$UA" -e "$REFERER" --data "@$FORM_BODY" -D "$HEADERS" \
        -o /dev/null "https://eshop.giants-software.com/download.php"; then
        rm -f "$FORM_BODY" "$HEADERS"
        err "Download form request failed; automatic retry blocked."
        exit 1
    fi
    IMG_URL=$(tr -d '\r' < "$HEADERS" | sed -n 's/^[Ll]ocation: *//p' | tail -n 1)
    rm -f "$FORM_BODY" "$HEADERS"
    case "$IMG_URL" in
        https://cdn.giants-software.com/*_ESD.img|https://cdn[0-9].giants-software.com/*_ESD.img)
            (umask 077; printf '%s\n' "$IMG_URL" > "$STATE_DIR/image-url") ;;
        *) err "GIANTS did not return a supported installer redirect; automatic retry blocked."; exit 1 ;;
    esac
fi

if [ -z "$IMG_URL" ]; then
    if [ "$DLC_ONLY" -eq 1 ]; then
        # No links at all means the serial was not accepted. Not fatal here —
        # the game is already installed and running matters more.
        warn "The portal returned no links for your serial — skipping DLC check."
        exit 0
    fi
    err "The portal returned no download link for your serial."
    err "That usually means the CD-key is invalid/not a GIANTS server license,"
    err "or the portal layout changed. Check GAME_SERIAL, or upload the installer"
    err "manually into ${INSTALLER_DIR}/."
    exit 1
fi

# ---- helper: resumable download with progress --------------------------------
download() {
    local url="$1" dest="$2" label="$3"
    local total cur pct
    total=$(curl -sI -A "$UA" -e "$REFERER" "$url" \
            | tr -d '\r' | awk -F': ' 'tolower($1)=="content-length"{print $2}' | tail -n1)

    if [ -f "$dest" ] && [ -n "$total" ]; then
        local have; have=$(stat -c%s "$dest" 2>/dev/null || echo 0)
        if [ "$have" = "$total" ]; then
            log "${label}: already fully downloaded (${total} bytes)."
            return 0
        fi
        log "${label}: resuming (${have}/${total} bytes already present)."
    fi

    log "${label}: downloading ${total:-?} bytes -> ${dest##*/}"
    # -C - resumes a partial file; -L follows redirects; --retry rides out drops.
    curl -fL -A "$UA" -e "$REFERER" -C - --retry 5 --retry-delay 5 \
         -o "$dest" "$url" >/tmp/fs25-curl.log 2>&1 &
    local pid=$!

    # Print a clean one-line-per-tick progress to the panel console.
    while kill -0 "$pid" 2>/dev/null; do
        cur=$(stat -c%s "$dest" 2>/dev/null || echo 0)
        if [ -n "$total" ] && [ "$total" -gt 0 ] 2>/dev/null; then
            pct=$(( cur * 100 / total ))
            log "${label}: ${pct}% (${cur}/${total} bytes)"
        else
            log "${label}: ${cur} bytes"
        fi
        sleep 20
    done
    wait "$pid"; local rc=$?

    if [ "$rc" -ne 0 ]; then
        err "${label}: download failed (curl rc=${rc}). See /tmp/fs25-curl.log"
        return 1
    fi
    if [ -n "$total" ]; then
        cur=$(stat -c%s "$dest" 2>/dev/null || echo 0)
        if [ "$cur" != "$total" ]; then
            err "${label}: size mismatch (${cur} != ${total}). Will retry on next boot."
            return 1
        fi
    fi
    log "${label}: done."
    return 0
}

# ---- 3. Download the base game -----------------------------------------------
# A finished release is final: with DOWNLOAD_DLC on, later boots still get here
# and must not fetch the ~20 GB image again.
if [ "$POLICY" = latest ] && [ -f "$STATE_DIR/base-complete" ]; then
    log "Base game: release for this refresh ID already downloaded."
elif [ "$DLC_ONLY" -eq 0 ] || [ "$POLICY" = latest ]; then
    IMG_DEST="${INSTALLER_DIR}/${IMG_URL##*/}"
    if [ "$POLICY" = latest ]; then
        mkdir -p "${INSTALLER_DIR}/releases/${REQUEST_ID}"
        IMG_DEST="${INSTALLER_DIR}/releases/${REQUEST_ID}/${IMG_URL##*/}"
    fi
    download "$IMG_URL" "${IMG_DEST}.part" "Base game" || exit 1
    mv "${IMG_DEST}.part" "$IMG_DEST"
    sha256sum "$IMG_DEST" > "${IMG_DEST}.sha256"
    if [ "$POLICY" = latest ]; then
        printf 'releases/%s/%s\n' "$REQUEST_ID" "${IMG_URL##*/}" > "${INSTALLER_DIR}/selected-installer.tmp"
        mv "${INSTALLER_DIR}/selected-installer.tmp" "${INSTALLER_DIR}/selected-installer"
    fi
    touch "$STATE_DIR/base-complete"
fi

# ---- 4. Download DLCs (optional, on by default) ------------------------------
case "${DOWNLOAD_DLC:-false}" in
    0|false|no|off) log "DLC download disabled." ;;
    *)
        # Windows DLC installers are the *.exe links (skip *.dmg = macOS).
        mapfile -t DLC_URLS < <(grep -ioE 'https://cdn[0-9]*\.giants-software\.com/[^"]+\.exe' "$PORTAL_HTML" | sort -u)
        if [ "${#DLC_URLS[@]}" -eq 0 ] && grep -q 'download-primary-form' "$PORTAL_HTML"; then
            warn "The current portal DLC forms are not supported; upload DLC installers manually."
        fi
        if [ "${#DLC_URLS[@]}" -gt 0 ]; then
            log "Found ${#DLC_URLS[@]} DLC download(s)."
            for url in "${DLC_URLS[@]}"; do
                dest="${DLC_DIR}/${url##*/}"
                download "$url" "$dest" "DLC ${url##*/}" || warn "DLC ${url##*/} failed (continuing)."
            done
        fi
        ;;
esac

log "Download step complete."
