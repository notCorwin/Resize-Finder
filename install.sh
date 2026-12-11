#!/usr/bin/env bash
set -euo pipefail

REPO_URL="https://github.com/notCorwin/Resize-Finder"
APP_NAME="Resize Finder"
LEGACY_APP_NAME="ResizeFinder"
ASSET_NAME="ResizeFinder.tar.gz"
BIN_NAME="resize-finder"
BUNDLE_ID="com.resizefinder.app"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
TMP_DIR=""

info() { printf '==> %s\n' "$*"; }
die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }
trap '[[ -n "$TMP_DIR" ]] && rm -rf "$TMP_DIR"' EXIT

[[ "$(uname -s)" == "Darwin" ]] || die "Resize Finder only supports macOS."
macos_major="$(sw_vers -productVersion | cut -d. -f1)"
(( macos_major >= 13 )) || die "Resize Finder requires macOS 13.0 or later."

install_app() {
    local src="$1" dst="${INSTALL_DIR%/}/${APP_NAME}.app" legacy_dst="${INSTALL_DIR%/}/${LEGACY_APP_NAME}.app"
    local check_dir="$INSTALL_DIR" use_sudo=0
    [[ -d "$check_dir" ]] || check_dir="$(dirname "$INSTALL_DIR")"
    if [[ ! -w "$check_dir" ]] || [[ -e "$dst" && ! -w "$dst" ]] || [[ -e "$legacy_dst" && ! -w "$legacy_dst" ]]; then
        [[ -t 0 ]] || sudo -n true 2>/dev/null || die "Administrator permission required for ${INSTALL_DIR}."
        use_sudo=1
    fi
    run_cmd() { if (( use_sudo )); then sudo "$@"; else "$@"; fi; }

    local old_req="" new_req=""
    if [[ -d "$dst" ]]; then
        old_req="$(codesign -d -r - "$dst" 2>&1 | grep '^designated =>' || true)"
    elif [[ -d "$legacy_dst" ]]; then
        old_req="$(codesign -d -r - "$legacy_dst" 2>&1 | grep '^designated =>' || true)"
    fi
    new_req="$(codesign -d -r - "$src" 2>&1 | grep '^designated =>' || true)"

    if pgrep -x "$BIN_NAME" >/dev/null 2>&1; then
        info "Stopping running Resize Finder..."
        osascript -e "tell application id \"${BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
        sleep 0.5
        pkill -x "$BIN_NAME" 2>/dev/null || true
    fi

    info "Installing to ${dst}..."
    run_cmd mkdir -p "$INSTALL_DIR"
    if [[ -e "$legacy_dst" && "$legacy_dst" != "$dst" ]]; then
        info "Removing legacy ${legacy_dst}..."
        run_cmd rm -rf "$legacy_dst"
    fi
    run_cmd rm -rf "$dst"
    run_cmd ditto "$src" "$dst"
    run_cmd xattr -dr com.apple.quarantine "$dst" 2>/dev/null || true

    if [[ "$new_req" == *cdhash* || ( -n "$old_req" && "$old_req" != "$new_req" ) ]]; then
        tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
    fi

    info "Installed! Launching Resize Finder..."
    open "$dst"
}

if [[ "${SOURCE:-0}" == "1" ]]; then
    xcode-select -p >/dev/null 2>&1 || die "Xcode Command Line Tools required (run: xcode-select --install)"

    repo=""
    script_path="${BASH_SOURCE[0]:-}"
    if [[ -n "$script_path" && -f "$script_path" ]]; then
        script_dir="$(cd "$(dirname "$script_path")" && pwd)"
        [[ -f "${script_dir}/scripts/build-app.sh" ]] && repo="$script_dir"
    fi
    if [[ -z "$repo" ]]; then
        TMP_DIR="$(mktemp -d)"
        repo="${TMP_DIR}/repo"
        info "Cloning repository..."
        git clone --depth 1 "${REPO_URL}.git" "$repo"
    fi

    info "Building from source..."
    bash "${repo}/scripts/build-app.sh"
    install_app "${repo}/dist/${APP_NAME}.app"
else
    TMP_DIR="$(mktemp -d)"
    base="${REPO_URL}/releases/latest/download"
    archive="${TMP_DIR}/${ASSET_NAME}"
    sha_file="${archive}.sha256"

    info "Downloading latest release..."
    curl -fsSL --retry 3 --retry-delay 1 -o "$archive" "${base}/${ASSET_NAME}"

    if curl -fsSL -o "$sha_file" "${base}/${ASSET_NAME}.sha256" 2>/dev/null; then
        expected="$(awk 'NR==1 { print $1 }' "$sha_file")"
        actual="$(shasum -a 256 "$archive" | awk '{ print $1 }')"
        [[ -z "$expected" || "$expected" == "$actual" ]] || die "SHA-256 checksum mismatch."
    fi

    tar -xzf "$archive" -C "$TMP_DIR"
    if [[ -d "${TMP_DIR}/${APP_NAME}.app" ]]; then
        install_app "${TMP_DIR}/${APP_NAME}.app"
    elif [[ -d "${TMP_DIR}/${LEGACY_APP_NAME}.app" ]]; then
        install_app "${TMP_DIR}/${LEGACY_APP_NAME}.app"
    else
        die "Release archive did not contain ${APP_NAME}.app."
    fi
fi
