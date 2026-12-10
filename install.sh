#!/usr/bin/env bash
set -euo pipefail

REPO_OWNER="notCorwin"
REPO_NAME="Resize-Finder"
DEFAULT_BRANCH="main"
REPO_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}.git"

APP_NAME="ResizeFinder"
BIN_NAME="resize-finder"
DISPLAY_NAME="Resize Finder"
BUNDLE_ID="com.resizefinder.app"
MIN_MACOS_MAJOR=13

LEGACY_LABEL="com.resizefinder.agent"
LEGACY_PLIST="$HOME/Library/LaunchAgents/${LEGACY_LABEL}.plist"
LEGACY_SUPPORT="$HOME/Library/Application Support/ResizeFinder"
LEGACY_LOGS="$HOME/Library/Logs/ResizeFinder"
CONFIG_DIR="$HOME/.config/resize-finder"
USER_UID="$(id -u)"

INSTALL_DIR="${INSTALL_DIR:-/Applications}"
VERSION=""
LAUNCH_APP=1
UNINSTALL=0
PURGE_CONFIG=0

TMP_DIR=""

info() {
    printf '==> %s\n' "$*"
}

warn() {
    printf 'Warning: %s\n' "$*" >&2
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<EOF
${DISPLAY_NAME} installer

Usage:
  ./install.sh [options]
  curl -fsSL https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${DEFAULT_BRANCH}/install.sh | bash
  curl -fsSL https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${DEFAULT_BRANCH}/install.sh | bash -s -- [options]

Options:
  --version <ref>        Build and install a specific git tag or branch (e.g. v1.0.0)
  --dir <path>           Target Applications directory (default: /Applications)
  --no-launch            Install without launching ${DISPLAY_NAME} afterwards
  --uninstall            Quit and remove ${APP_NAME}.app from the target directory
  --purge-config         With --uninstall, also remove ~/.config/resize-finder and preferences
  -h, --help             Show this help message

Environment variables:
  INSTALL_DIR            Default target directory (overridden by --dir)
  CODESIGN_IDENTITY      Optional codesign identity when building from source
  BUILD_ARCHS            Optional architectures passed to scripts/build-app.sh
EOF
}

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --version)
                [[ $# -ge 2 ]] || die "--version requires an argument"
                VERSION="$2"
                shift 2
                ;;
            --version=*)
                VERSION="${1#*=}"
                [[ -n "$VERSION" ]] || die "--version requires a non-empty value"
                shift
                ;;
            --dir|--install-dir)
                [[ $# -ge 2 ]] || die "$1 requires an argument"
                INSTALL_DIR="$2"
                shift 2
                ;;
            --dir=*|--install-dir=*)
                INSTALL_DIR="${1#*=}"
                [[ -n "$INSTALL_DIR" ]] || die "--dir requires a non-empty value"
                shift
                ;;
            --no-launch|--no-open)
                LAUNCH_APP=0
                shift
                ;;
            --uninstall)
                UNINSTALL=1
                shift
                ;;
            --purge-config)
                PURGE_CONFIG=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                die "Unknown option: $1 (run with --help for usage)"
                ;;
        esac
    done
}

check_macos() {
    if [[ "$(uname -s)" != "Darwin" ]]; then
        die "${DISPLAY_NAME} only supports macOS."
    fi

    local macos_ver macos_major
    macos_ver="$(sw_vers -productVersion 2>/dev/null || echo "")"
    macos_major="${macos_ver%%.*}"
    if [[ -n "$macos_major" && "$macos_major" -lt "$MIN_MACOS_MAJOR" ]]; then
        die "${DISPLAY_NAME} requires macOS ${MIN_MACOS_MAJOR}.0 or later (detected ${macos_ver})."
    fi
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "Required command '$1' not found.${2:+ $2}"
}

detect_local_repo() {
    local script_path="${BASH_SOURCE[0]:-}"
    if [[ -z "$script_path" || ! -f "$script_path" ]]; then
        return 1
    fi
    local script_dir candidate
    script_dir="$(cd "$(dirname "$script_path")" && pwd)"
    for candidate in "$script_dir" "$(cd "${script_dir}/.." && pwd)"; do
        if [[ -f "${candidate}/Package.swift" && -f "${candidate}/scripts/build-app.sh" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

needs_sudo_for_install() {
    local target_app="$1"
    if [[ -e "$target_app" ]]; then
        [[ ! -w "$target_app" || ! -w "$INSTALL_DIR" ]]
        return
    fi
    if [[ -d "$INSTALL_DIR" ]]; then
        [[ ! -w "$INSTALL_DIR" ]]
        return
    fi
    local parent_dir
    parent_dir="$(dirname "$INSTALL_DIR")"
    [[ ! -w "$parent_dir" ]]
}

run_privileged() {
    local use_sudo="$1"
    shift
    if [[ "$use_sudo" -eq 1 ]]; then
        if [[ ! -t 0 ]] && ! sudo -n true 2>/dev/null; then
            die "Administrator permission is required to modify '${INSTALL_DIR}', but stdin is not interactive. Re-run with '--dir \"\$HOME/Applications\"' or run the script interactively."
        fi
        sudo "$@"
    else
        "$@"
    fi
}

remove_legacy_agent() {
    if launchctl print "gui/${USER_UID}/${LEGACY_LABEL}" >/dev/null 2>&1; then
        info "Unloading legacy LaunchAgent (${LEGACY_LABEL})..."
        launchctl bootout "gui/${USER_UID}/${LEGACY_LABEL}" || true
    fi
    if [[ -f "$LEGACY_PLIST" ]]; then
        rm -f "$LEGACY_PLIST"
    fi
}

get_designated_req() {
    if [[ -d "$1" ]] && command -v codesign >/dev/null 2>&1; then
        codesign -d -r - "$1" 2>&1 | grep '^designated =>' || true
    fi
}

stop_running_app() {
    local target_app="${1:-}"
    local pids=""

    if [[ -n "$target_app" ]]; then
        pids="$(pgrep -f "^${target_app}/Contents/MacOS/${BIN_NAME}" 2>/dev/null || true)"
    else
        pids="$(pgrep -x "$BIN_NAME" 2>/dev/null || true)"
    fi

    if [[ -z "$pids" ]]; then
        return 0
    fi

    info "Stopping running ${DISPLAY_NAME}..."
    if [[ -z "$target_app" ]]; then
        osascript -e "tell application id \"${BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
    else
        kill -TERM $pids 2>/dev/null || true
    fi

    local i
    for i in 1 2 3 4 5 6; do
        if [[ -n "$target_app" ]]; then
            pids="$(pgrep -f "^${target_app}/Contents/MacOS/${BIN_NAME}" 2>/dev/null || true)"
        else
            pids="$(pgrep -x "$BIN_NAME" 2>/dev/null || true)"
        fi
        [[ -z "$pids" ]] && return 0
        sleep 0.5
    done

    kill -TERM $pids 2>/dev/null || true
    sleep 1

    if [[ -n "$target_app" ]]; then
        pids="$(pgrep -f "^${target_app}/Contents/MacOS/${BIN_NAME}" 2>/dev/null || true)"
    else
        pids="$(pgrep -x "$BIN_NAME" 2>/dev/null || true)"
    fi
    if [[ -n "$pids" ]]; then
        kill -KILL $pids 2>/dev/null || true
        sleep 0.5
    fi
}

install_app_bundle() {
    local source_app="$1"
    local target_app="${INSTALL_DIR}/${APP_NAME}.app"
    local use_sudo=0

    [[ -d "$source_app" ]] || die "App bundle not found at: ${source_app}"

    remove_legacy_agent

    if needs_sudo_for_install "$target_app"; then
        use_sudo=1
        info "Administrator permission required to write to ${INSTALL_DIR}"
    fi

    local old_req new_req
    old_req="$(get_designated_req "$target_app")"
    new_req="$(get_designated_req "$source_app")"

    if [[ "$LAUNCH_APP" -eq 1 ]]; then
        stop_running_app
    else
        stop_running_app "$target_app"
    fi

    info "Installing ${APP_NAME}.app to ${INSTALL_DIR}..."
    run_privileged "$use_sudo" mkdir -p "$INSTALL_DIR"
    if [[ -e "$target_app" ]]; then
        run_privileged "$use_sudo" rm -rf "$target_app"
    fi
    run_privileged "$use_sudo" ditto "$source_app" "$target_app"
    run_privileged "$use_sudo" xattr -dr com.apple.quarantine "$target_app" 2>/dev/null || true

    # Only reset TCC Accessibility when signature is ad-hoc (cdhash-bound) or signing identity changed.
    # When signed with a stable certificate and unchanged requirement, macOS preserves permission automatically.
    local need_tcc_reset=0
    case "$new_req" in
        *cdhash*)
            need_tcc_reset=1
            info "Ad-hoc signature detected: clearing stale Accessibility entry so you don't have to remove it manually."
            ;;
        *)
            if [[ -n "$old_req" && "$old_req" != "$new_req" ]]; then
                need_tcc_reset=1
                info "Code-signing identity changed: clearing previous Accessibility entry once."
            else
                info "Stable code signature unchanged: existing Accessibility permission will be preserved."
            fi
            ;;
    esac

    if [[ "$need_tcc_reset" -eq 1 ]] && command -v tccutil >/dev/null 2>&1; then
        tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
        tccutil reset Accessibility "$LEGACY_LABEL" >/dev/null 2>&1 || true
    fi

    local installed_version=""
    if [[ -f "${target_app}/Contents/Info.plist" ]]; then
        installed_version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${target_app}/Contents/Info.plist" 2>/dev/null || true)"
    fi

    if [[ -n "$installed_version" ]]; then
        info "Installed ${DISPLAY_NAME} v${installed_version} at ${target_app}"
    else
        info "Installed ${DISPLAY_NAME} at ${target_app}"
    fi

    if [[ "$LAUNCH_APP" -eq 1 ]]; then
        info "Launching ${DISPLAY_NAME}..."
        open "$target_app"
    fi

    cat <<EOF

Done!
- App path: ${target_app}
- Reopen Settings anytime: open "${target_app}"
- Required permission: System Settings -> Privacy & Security -> Accessibility
EOF
}

uninstall_app() {
    local target_app="${INSTALL_DIR}/${APP_NAME}.app"
    stop_running_app "$target_app"
    remove_legacy_agent

    if [[ -e "$target_app" ]]; then
        local use_sudo=0
        if needs_sudo_for_install "$target_app"; then
            use_sudo=1
            info "Administrator permission required to remove ${target_app}"
        fi
        info "Removing ${target_app}..."
        run_privileged "$use_sudo" rm -rf "$target_app"
    else
        info "${target_app} is not installed."
    fi

    local path
    for path in "$LEGACY_SUPPORT" "$LEGACY_LOGS"; do
        if [[ -e "$path" ]]; then
            info "Removing ${path}..."
            rm -rf "$path"
        fi
    done

    if [[ "$PURGE_CONFIG" -eq 1 ]]; then
        if [[ -d "$CONFIG_DIR" ]]; then
            info "Removing ${CONFIG_DIR}..."
            rm -rf "$CONFIG_DIR"
        fi
        defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
    elif [[ -d "$CONFIG_DIR" ]]; then
        info "Preserved config directory: ${CONFIG_DIR} (pass --purge-config to remove it too)"
    fi

    info "Uninstalled ${DISPLAY_NAME}."
}

install_from_source() {
    require_cmd swift "Install Xcode Command Line Tools with: xcode-select --install"
    require_cmd iconutil
    require_cmd codesign
    require_cmd ditto

    local repo_dir=""
    if [[ -z "$VERSION" ]] && repo_dir="$(detect_local_repo)"; then
        info "Building ${DISPLAY_NAME} from local repository (${repo_dir})..."
    else
        require_cmd git "Install Xcode Command Line Tools with: xcode-select --install"
        TMP_DIR="$(mktemp -d)"
        repo_dir="${TMP_DIR}/${REPO_NAME}"
        if [[ -n "$VERSION" ]]; then
            info "Cloning ${REPO_OWNER}/${REPO_NAME} (${VERSION})..."
            git clone --depth 1 --branch "$VERSION" "$REPO_URL" "$repo_dir"
        else
            info "Cloning ${REPO_OWNER}/${REPO_NAME}..."
            git clone --depth 1 "$REPO_URL" "$repo_dir"
        fi
    fi

    bash "${repo_dir}/scripts/build-app.sh"
    install_app_bundle "${repo_dir}/dist/${APP_NAME}.app"
}

main() {
    parse_args "$@"
    if [[ "$INSTALL_DIR" != "/" ]]; then
        INSTALL_DIR="${INSTALL_DIR%/}"
    fi
    check_macos

    if [[ "$UNINSTALL" -eq 1 ]]; then
        uninstall_app
        exit 0
    fi

    install_from_source
}

main "$@"
