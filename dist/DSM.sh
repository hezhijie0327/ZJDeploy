#!/bin/bash
# Copyright 2026 Zhijie He
# Licensed under Apache-2.0 WITH Commons-Clause-1.0. See LICENSE.
#
# GENERATED FILE - edit src/ and run ./build.sh to regenerate.
# For a one-off tweak you may edit the Configuration block below.
#
## How to get and use?
# curl "https://source.zhijie.online/ZJDeploy/main/dist/DSM.sh" | sudo bash
# wget -qO- "https://source.zhijie.online/ZJDeploy/main/dist/DSM.sh" | sudo bash
ZJDEPLOY_STATE_ID="dsm" # resume state namespace (injected by build.sh)
ZJDEPLOY_VERSION="2.0.0" # banner version (injected by build.sh)
# ============================================================================
# Configuration - shared across all platforms
# Common knobs shared by every generated script. Platform config files add
# platform-specific defaults on top of these. Every knob is env-overridable.
# ============================================================================

## Resume / progress
# State lives under the running user's home. ZJDEPLOY_FORCE=true re-runs all.
ZJDEPLOY_STATE_DIR="${ZJDEPLOY_STATE_DIR:-${HOME}/.zjdeploy}"
ZJDEPLOY_FORCE="${ZJDEPLOY_FORCE:-false}"

## Credentials
OPENSSH_PASSWORD="${OPENSSH_PASSWORD:-}"
GPG_PUBKEY="${GPG_PUBKEY:-DD982DAAB9C71C78F9563E5207EB56787030D792}"

## Identity (Git)
GIT_USER_NAME="${GIT_USER_NAME:-}"
GIT_USER_EMAIL="${GIT_USER_EMAIL:-}"
GIT_USER_SIGNINGKEY="${GIT_USER_SIGNINGKEY:-}"
GIT_COMMIT_GPGSIGN="${GIT_COMMIT_GPGSIGN:-false}"
GIT_GPG_PROGRAM="${GIT_GPG_PROGRAM:-gpg}"
GIT_HTTP_PROXY="${GIT_HTTP_PROXY:-}"
GIT_HTTPS_PROXY="${GIT_HTTPS_PROXY:-}"

## Proxy / mirrors
GHPROXY_URL="${GHPROXY_URL:-}" # GitHub proxy: bare domain or full URL (scheme optional)
PROXY_URL="${PROXY_URL:-http://vpn.zhijie.online:7890}" # zsh proxy_on helper
PROXY_PROTOCOL="${PROXY_PROTOCOL:-socks5}" # proxychains upstream
PROXY_IP="${PROXY_IP:-127.0.0.1}"
PROXY_PORT="${PROXY_PORT:-7891}"
PROXY_USERNAME="${PROXY_USERNAME:-}"
PROXY_PASSWORD="${PROXY_PASSWORD:-}"

## Zsh
ZSH_THEME="${ZSH_THEME:-ys}"
# ============================================================================
# Configuration - Synology DSM
# Platform additions on top of config/common.sh. Runs as root via sudo; the
# operator account is taken from SUDO_USER.
# ============================================================================

## Resume / progress
ZJDEPLOY_STEP_TOTAL=10 # must match the RunStep count (lint.sh checks)

## Package Center (third-party feeds + packages to install)
# PKG_SOURCES entries are "name|url"; they are merged into
# /usr/syno/etc/packages/feeds (existing feeds are kept, deduped by URL).
# PKG_PACKAGES are feed package ids, installed via
# `synopkg install_from_server` and left on their default autostart; list
# installed ids with `synopkg list`. The set below is what a fresh DSM needs
# for the rest of this script to be effective (git/zsh/gnuPG are required by
# the OMZ, zsh and GPG steps) plus the SynoCli suite.
PKG_SOURCES=(
    "SynoCommunity|https://packages.synocommunity.com/"
)
PKG_PACKAGES=(
    "git" # required by InstallOhMyZsh
    "gnupg" # required by ConfigureGPG
    "vim"
    "zsh-static" # required by ConfigureZsh / ConfigureDefaultShell
    "python314"
    "ffmpeg8"
    "synocli-file"
    "synocli-disk"
    "synocli-monitor"
    "synocli-net"
    "synocli-misc"
    "synocli-videodriver"
    "synocli-videodriver-tools"
)

## Docker (Container Manager) registry mirrors
# Empty by default: dockerd.json is left untouched (your existing mirrors
# are kept). Fill the list to have the registry-mirrors value rewritten
# declaratively - only that key changes; data-root, the DSM "db" log-driver
# and storage-driver stay untouched. The package is restarted to apply. In
# the Package Center registry settings keep the checkmark on the v2
# "Docker Hub" entry, not "Docker Hub (v1)".
DOCKER_REGISTRY_MIRRORS=()

## Zsh
ZSH_BUILD_IN_PLUGINS="${ZSH_BUILD_IN_PLUGINS:-aliases colored-man-pages command-not-found common-aliases docker docker-compose extract git history ssh sudo}"
# ============================================================================
# core.sh - logging, error handling and the resume/progress state machine
# Shared across all platforms (DSM / macOS / Ubuntu / Proxmox VE / Reinstall).
# Part of the generated single-file scripts; not executable on its own.
# Compatible with bash 3.2 (macOS system bash) - avoid bash 4+ features here.
# ============================================================================

set -Eeuo pipefail

# The config block concatenates before this file and defines
# ZJDEPLOY_STATE_DIR (~/.zjdeploy); the :- fallback is a safety net for
# standalone sourcing (unit tests source this file directly).
ZJDEPLOY_STATE_DIR="${ZJDEPLOY_STATE_DIR:-${HOME}/.zjdeploy}"

# One structured run log per execution: every Log* line lands here
# (timestamped) in addition to the console, under ~/.zjdeploy/logs/.
# InitRun picks the per-run file - anything logging before InitRun stays
# console-only.
LogFile() {
    [ -n "${ZJDEPLOY_LOG_FILE:-}" ] || return 0  # logging starts at InitRun
    printf '[%s] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >> "$ZJDEPLOY_LOG_FILE" 2> /dev/null || true
    chmod 600 "$ZJDEPLOY_LOG_FILE" 2> /dev/null || true
}

LogInfo() {
    # /dev/tty keeps console lines visible even while a step's own output
    # is redirected into the run log; non-interactive contexts lose only
    # the console copy (the log always has it).
    printf '[ZJDeploy] %s\n' "$*" > /dev/tty 2> /dev/null || printf '[ZJDeploy] %s\n' "$*"
    LogFile "$*"
}

# RunLogged
# Runs a command with stdout+stderr captured into the run log (indented
# between begin/end markers with the exit status); the console stays on
# the step lines - tail -f the current run log to watch live. The
# command's exit status propagates.
RunLogged() {
    local output status
    output=$( { "$@"; } 2>&1 ) && status=0 || status=$?
    if [ -n "${ZJDEPLOY_LOG_FILE:-}" ]; then
        LogFile "---- begin: $* ----"
        if [ -n "$output" ]; then
            printf '%s\n' "$output" | sed 's/^/    /' >> "$ZJDEPLOY_LOG_FILE" 2> /dev/null || true
        fi
        LogFile "---- end: $* (exit ${status}) ----"
    fi
    return "$status"
}

LogWarn() {
    printf '[ZJDeploy] WARNING: %s\n' "$*" > /dev/tty 2> /dev/null || printf '[ZJDeploy] WARNING: %s\n' "$*" >&2
    LogFile "WARNING: $*"
}

Die() {
    printf '[ZJDeploy] ERROR: %s\n' "$*" > /dev/tty 2> /dev/null || printf '[ZJDeploy] ERROR: %s\n' "$*" >&2
    LogFile "ERROR: $*"
    if [ -f "$ZJDEPLOY_STATE_DIR/credentials.txt" ]; then
        printf '[ZJDeploy] NOTE: credentials minted so far are in %s\n' "$ZJDEPLOY_STATE_DIR/credentials.txt" >&2
        LogFile "credentials minted so far are in $ZJDEPLOY_STATE_DIR/credentials.txt"
    fi
    exit 1
}

# LogSeparator
# Full-width separator line for summary blocks; every block that frames a
# report prints these through here instead of inlining the dashes.
LogSeparator() {
    LogInfo "============================================================"
}

HaveCommand() {
    command -v "$1" > /dev/null 2>&1
}

RequireRoot() {
    if [ "$(id -u)" -ne 0 ]; then
        Die "this script must run as root (use sudo)"
    fi
}

# Move an existing file/directory aside instead of destroying it, so a re-run
# never wipes keys or configuration without a recovery path.
BackupPath() {
    local target="$1" backup
    if [ -e "$target" ]; then
        backup="${target}.bak.$(date '+%Y%m%d%H%M%S')"
        mv "$target" "$backup"
        LogInfo "backed up ${target} -> ${backup}"
    fi
}

# RecordCredential
# Append one name=value credential to credentials.txt inside the state
# directory (0600), next to `state` - minted passwords survive a mid-run
# failure. Debian-family platforms only (runs as root); unused on
# DSM/macOS.
RecordCredential() {
    local name="$1" value="$2"
    mkdir -p "$ZJDEPLOY_STATE_DIR"
    printf '%s=%s\n' "$name" "$value" >> "$ZJDEPLOY_STATE_DIR/credentials.txt"
    chmod 600 "$ZJDEPLOY_STATE_DIR/credentials.txt" 2> /dev/null || true
}

# MintRandomPassword
# 16 alphanumeric characters (~95 bits) from /dev/urandom: 16 bytes base64
# encoded, padding and +/ stripped, truncated to 16 (head reads the pipe
# fully fed by head -c, so no SIGPIPE games under pipefail). Same shape as
# the reinstall entry script's password. Linux-only; used when a password
# knob is left empty.
MintRandomPassword() {
    head -c 16 /dev/urandom | base64 | tr -d '=+/' | head -c 16
}

WarnDefaultPassword() {
    local name="$1" value="$2" default_value="$3"
    if [ "$value" = "$default_value" ]; then
        LogWarn "${name} is using the built-in default; change it after deployment or override it with ${name}=<value> before running"
    fi
}

# Under `curl | sudo bash`, whoami is root; SUDO_USER is the real operator.
# Used by DSM/macOS; debian platforms use DEFAULT_USERNAME instead.
GetCurrentUsername() {
    # shellcheck disable=SC2034
    CURRENT_USERNAME="${SUDO_USER:-$(whoami)}"
}

# Detect the package architecture (amd64 | arm64); anything else is fatal.
GetOSArchitecture() {
    if HaveCommand dpkg; then
        OS_ARCHITECTURE=$(dpkg --print-architecture)
    else
        case "$(uname -m)" in
            aarch64) OS_ARCHITECTURE="arm64" ;;
            x86_64) OS_ARCHITECTURE="amd64" ;;
        esac
    fi
    case "${OS_ARCHITECTURE:-}" in
        amd64|arm64) ;;
        *) Die "Unsupported architecture." ;;
    esac
}

SetGHProxyDomain() {
    GHPROXY_URL="${GHPROXY_URL:-}"
    if [ -n "$GHPROXY_URL" ]; then
        # Accept a bare domain (proxy.example.com) or a full URL
        # (https://proxy.example.com[/]); keep any given scheme.
        case "$GHPROXY_URL" in
            *://*) ;;
            *) GHPROXY_URL="https://${GHPROXY_URL}" ;;
        esac
        # Normalize to exactly one trailing slash.
        while [ "$GHPROXY_URL" != "${GHPROXY_URL%/}" ]; do
            GHPROXY_URL="${GHPROXY_URL%/}"
        done
        export GHPROXY_URL="${GHPROXY_URL}/"
    fi
}

# ShowBanner
# Print the startup banner (ASCII logo, version, project link) to the
# console; decorative and console-only (the run log starts at InitRun).
# The banner body below is pasted verbatim: to update it, replace the
# lines between the ZJDEPLOY_BANNER_EOF markers as-is - keep the
# {version} placeholder, it is substituted with ZJDEPLOY_VERSION
# (injected by build.sh) at runtime.
ShowBanner() {
    local banner
    banner=$(cat <<'ZJDEPLOY_BANNER_EOF'
███████╗     ██╗██████╗ ███████╗██████╗ ██╗      ██████╗ ██╗   ██╗
╚══███╔╝     ██║██╔══██╗██╔════╝██╔══██╗██║     ██╔═══██╗╚██╗ ██╔╝
  ███╔╝      ██║██║  ██║█████╗  ██████╔╝██║     ██║   ██║ ╚████╔╝
 ███╔╝  ██   ██║██║  ██║██╔══╝  ██╔═══╝ ██║     ██║   ██║  ╚██╔╝
███████╗╚█████╔╝██████╔╝███████╗██║     ███████╗╚██████╔╝   ██║   ██╗
╚══════╝ ╚════╝ ╚═════╝ ╚══════╝╚═╝     ╚══════╝ ╚═════╝    ╚═╝   ╚═╝
  {version}

  Automated deployment scripts — multi-platform service deployment
  and update automation.
  https://github.com/hezhijie0327/ZJDeploy
_____________________________________\o/_____________________________
ZJDEPLOY_BANNER_EOF
)
    printf '%s\n' "${banner//\{version\}/${ZJDEPLOY_VERSION:-unknown}}"
}

## Resume + progress
# Each orchestration step runs through RunStep. A step is recorded in the state
# file only after it succeeds, so an interrupted run resumes at the first
# unfinished step. ZJDEPLOY_FORCE=true clears the state and re-runs everything.
# Platform must set: ZJDEPLOY_STATE_DIR, ZJDEPLOY_STEP_TOTAL.
GetStateFile() {
    # Namespaced per script: deployment and reinstall runs on the same
    # host must never read each other's step lists.
    printf '%s/state-%s\n' "$ZJDEPLOY_STATE_DIR" "${ZJDEPLOY_STATE_ID:-main}"
}

StepDone() {
    local state_file
    state_file=$(GetStateFile)
    [ -f "$state_file" ] && grep -qxF "$1" "$state_file"
}

MarkStep() {
    mkdir -p "$ZJDEPLOY_STATE_DIR"
    printf '%s\n' "$1" >> "$(GetStateFile)"
}

StepsCompleted() {
    local state_file
    state_file=$(GetStateFile)
    if [ -f "$state_file" ]; then
        wc -l < "$state_file" | tr -d ' '
    else
        printf '0\n'
    fi
}

RenderProgress() {
    local label="$1" total="${ZJDEPLOY_STEP_TOTAL:-0}" completed width=20 filled percent bar
    completed=$(StepsCompleted)
    if [ "$total" -le 0 ]; then
        LogInfo "$label"
        return 0
    fi
    # Clamp: a polluted or foreign state file must not render 53/6 (883%).
    [ "$completed" -le "$total" ] || completed="$total"
    percent=$((completed * 100 / total))
    filled=$((completed * width / total))
    bar="$(printf '%*s' "$filled" '' | tr ' ' '#')$(printf '%*s' "$((width - filled))" '' | tr ' ' '-')"
    LogInfo "[${bar}] ${completed}/${total} (${percent}%) ${label}"
}

RunStep() {
    local step_id="$1"
    shift
    if [ "${ZJDEPLOY_FORCE:-false}" != "true" ] && StepDone "$step_id"; then
        LogFile "step ${step_id}: skipped (done in a previous run)"
        LogInfo "skip ${step_id} (completed in a previous run)"
        return 0
    fi
    local step_started
    step_started=$(date +%s)
    LogFile "step ${step_id}: running"
    RenderProgress "running ${step_id}"
    # Braces (not parens): the step keeps the current shell so globals it
    # sets survive, while ALL of its output - bare commands, forgotten
    # captures, failure stderr - lands in the run log for audit. The
    # console keeps only the Log* lines (they go to /dev/tty).
    {
        "$@"
    } >> "${ZJDEPLOY_LOG_FILE:-/dev/null}" 2>&1
    MarkStep "$step_id"
    LogFile "step ${step_id}: done ($(( $(date +%s) - step_started ))s)"
}

InitRun() {
    ZJDEPLOY_LOG_FILE="${ZJDEPLOY_STATE_DIR}/logs/$(date -u '+%Y%m%dT%H%M%SZ').log"
    mkdir -p "$ZJDEPLOY_STATE_DIR/logs" 2> /dev/null || true
    chmod 700 "$ZJDEPLOY_STATE_DIR/logs" 2> /dev/null || true
    local completed_count
    completed_count=$(StepsCompleted)
    LogInfo "run log: ${ZJDEPLOY_LOG_FILE}"
    LogFile "===== run started (force=${ZJDEPLOY_FORCE:-false}, ${completed_count}/${ZJDEPLOY_STEP_TOTAL} steps already complete) ====="
    if [ "${ZJDEPLOY_FORCE:-false}" = "true" ]; then
        rm -f "$(GetStateFile)"
        LogInfo "ZJDEPLOY_FORCE=true: re-running all steps"
    elif [ "$completed_count" -gt 0 ]; then
        LogInfo "resuming: ${completed_count}/${ZJDEPLOY_STEP_TOTAL} steps already complete"
    fi
    # Keep the last 10 run logs.
    ls -1t "$ZJDEPLOY_STATE_DIR/logs/" 2> /dev/null | tail -n +11 |
        while IFS= read -r old_log; do
            rm -f "${ZJDEPLOY_STATE_DIR}/logs/${old_log}" 2> /dev/null || true
        done
}

trap 'Die "failed at line ${LINENO}: ${BASH_COMMAND}"' ERR
# ============================================================================
# modules/git.sh - global git configuration (all platforms, bash 3.2+)
# Uses the GIT_* knobs from config/common.sh.
# ============================================================================

ApplyGitConfig() {
    local gitconfig_key_list=(
        "commit.gpgsign"
        "gpg.program"
        "http.proxy"
        "https.proxy"
        "user.name"
        "user.email"
        "user.signingkey"
        "url.${GHPROXY_URL}https://github.com/.insteadOf"
    )
    local gitconfig_value_list=(
        "${GIT_COMMIT_GPGSIGN:-false}"
        "${GIT_GPG_PROGRAM:-gpg}"
        "${GIT_HTTP_PROXY:-}"
        "${GIT_HTTPS_PROXY:-}"
        "${GIT_USER_NAME:-}"
        "${GIT_USER_EMAIL:-}"
        "${GIT_USER_SIGNINGKEY:-}"
        "https://github.com/"
    )
    local i
    for i in "${!gitconfig_key_list[@]}"; do
        git config --global --unset "${gitconfig_key_list[$i]}" || true
        if [ -n "${gitconfig_value_list[$i]}" ]; then
            git config --global "${gitconfig_key_list[$i]}" "${gitconfig_value_list[$i]}"
        fi
    done
}

ConfigureGit() {
    HaveCommand git || return 0
    ApplyGitConfig
    # On root-run platforms the default user gets a baseline config without
    # the operator's personal identity (configure that per user later).
    if [ "$(id -u)" -eq 0 ] && [ -n "${DEFAULT_USERNAME:-}" ]; then
        local user_gitconfig="/home/${DEFAULT_USERNAME}/.gitconfig"
        git config --file "$user_gitconfig" commit.gpgsign "${GIT_COMMIT_GPGSIGN:-false}"
        git config --file "$user_gitconfig" gpg.program "${GIT_GPG_PROGRAM:-gpg}"
        git config --file "$user_gitconfig" "url.${GHPROXY_URL}https://github.com/.insteadOf" "https://github.com/"
        chown "$DEFAULT_USERNAME:$DEFAULT_USERNAME" "$user_gitconfig"
    fi
}
# ============================================================================
# modules/gpg.sh - GPG key setup with SSH authentication support
# (all platforms, bash 3.2+)
# Platform must set: GPG_HOME, GPG_KEYSERVER, GPG_PINENTRY (may be empty),
# and optionally GPG_HOME_OWNER (user:group) when running as root.
# ============================================================================

ConfigureGPG() {
    HaveCommand gpg || return 0
    GPG_PUBKEY="${GPG_PUBKEY:-DD982DAAB9C71C78F9563E5207EB56787030D792}"
    BackupPath "$GPG_HOME"
    mkdir -p "$GPG_HOME"
    export GNUPGHOME="$GPG_HOME"
    RunLogged gpg --keyserver "$GPG_KEYSERVER" --recv "$GPG_PUBKEY" || Die "failed to receive GPG key ${GPG_PUBKEY}"
    printf '%s:6:\n' "$GPG_PUBKEY" | gpg --import-ownertrust
    GPG_PUBKEY_ID_A=$(gpg --list-keys --keyid-format LONG | awk '/^(pub|sub)/ && /\[A\]/ {split($2, a, "/"); print a[2]}' | head -n 1)
    GPG_PUBKEY_ID_C=$(gpg --list-keys --keyid-format LONG | awk '/^(pub|sub)/ && /\[C\]/ {split($2, a, "/"); print a[2]}' | head -n 1)
    if [ -n "$GPG_PUBKEY_ID_A" ]; then
        {
            printf '%s\n' "enable-ssh-support"
            if [ -n "$GPG_PINENTRY" ]; then
                printf '%s\n' "pinentry-program ${GPG_PINENTRY}"
            fi
        } > "${GPG_HOME}/gpg-agent.conf"
        printf '%s\n' "$GPG_PUBKEY_ID_A" > "${GPG_HOME}/sshcontrol"
    fi
    if [ -n "$GPG_PUBKEY_ID_C" ]; then
        gpg --export-ssh-key "$GPG_PUBKEY_ID_C" > "${GPG_HOME}/authorized_keys"
    fi
    gpgconf --kill gpg-agent > /dev/null 2>&1 || true
    unset GNUPGHOME
    if [ -n "${GPG_HOME_OWNER:-}" ]; then
        chown -R "$GPG_HOME_OWNER" "$GPG_HOME"
    fi
    find "$GPG_HOME" -type d -exec chmod 700 {} +
    find "$GPG_HOME" -type f -exec chmod 600 {} +
}
# ============================================================================
# modules/ssh.sh - SSH key pair generation and per-user .ssh initialization
# (all platforms, bash 3.2+)
# ============================================================================

# Generate the user key pairs (ecdsa/ed25519/rsa) inside an existing .ssh dir.
# DSA is intentionally gone: OpenSSH >= 9.8 disables it, 10.x removed it.
GenerateSSHKeys() {
    local ssh_dir="$1" comment="$2"
    RunLogged ssh-keygen -t ecdsa -b 384 -f "${ssh_dir}/id_ecdsa" -C "$comment" -N "${OPENSSH_PASSWORD:-}"
    RunLogged ssh-keygen -t ed25519 -f "${ssh_dir}/id_ed25519" -C "$comment" -N "${OPENSSH_PASSWORD:-}"
    RunLogged ssh-keygen -t rsa -b 4096 -f "${ssh_dir}/id_rsa" -C "$comment" -N "${OPENSSH_PASSWORD:-}"
    chmod 400 "${ssh_dir}"/id_*
    chmod 644 "${ssh_dir}"/id_*.pub
}

GenerateHostSSHKeys() {
    local ssh_dir="$1" comment="$2"
    rm -f "${ssh_dir}"/ssh_host_*
    RunLogged ssh-keygen -t ecdsa -b 384 -f "${ssh_dir}/ssh_host_ecdsa_key" -C "$comment" -N "${OPENSSH_PASSWORD:-}"
    RunLogged ssh-keygen -t ed25519 -f "${ssh_dir}/ssh_host_ed25519_key" -C "$comment" -N "${OPENSSH_PASSWORD:-}"
    RunLogged ssh-keygen -t rsa -b 4096 -f "${ssh_dir}/ssh_host_rsa_key" -C "$comment" -N "${OPENSSH_PASSWORD:-}"
    chmod 400 "${ssh_dir}"/ssh_host_*
    chmod 644 "${ssh_dir}"/ssh_host_*.pub
}

# Initialize a user .ssh dir: back up any existing one, create the skeleton,
# generate the key pairs, fix permissions. Callers that import authorized_keys
# from GPG_HOME do so afterwards (the mv replaces the placeholder file).
# Pass owner (user:group) when running as root; empty owner = skip chown.
InitUserSSHDir() {
    local ssh_dir="$1" comment="$2" owner="${3:-}"
    BackupPath "$ssh_dir"
    mkdir -p "$ssh_dir"
    touch "${ssh_dir}/authorized_keys" "${ssh_dir}/known_hosts"
    GenerateSSHKeys "$ssh_dir" "$comment"
    chmod 600 "${ssh_dir}/authorized_keys"
    chmod 644 "${ssh_dir}/known_hosts"
    chmod 700 "$ssh_dir"
    if [ -n "$owner" ]; then
        chown -R "$owner" "$ssh_dir"
    fi
}
# ============================================================================
# modules/zsh.sh - oh-my-zsh installation and .zshrc generation
# (all platforms, bash 3.2+)
# Platform must set: ZSH_PATHS (array). ConfigureZsh additionally needs
# ZSH_HOME, ZSH_BUILD_IN_PLUGINS, ZSH_EXTRA_EXPORTS (array, may be empty),
# ZSH_TRAPEXIT (true/false), ZSH_OWNER (may be empty); InstallOhMyZsh needs
# OMZ_HOME, OMZ_OWNER (may be empty).
# ============================================================================

GenerateCommandPath() {
    DEFAULT_PATH=""
    local path_entry
    for path_entry in "${ZSH_PATHS[@]}"; do
        DEFAULT_PATH="${path_entry}:${DEFAULT_PATH}"
    done
    DEFAULT_PATH="${DEFAULT_PATH%:}"
}

GenerateOMZProfile() {
    local proxy_url="${PROXY_URL:-http://vpn.zhijie.online:7890}"
    local no_proxy='localhost,127.0.0.1,::1'
    local external_plugins="zsh-autosuggestions zsh-completions zsh-history-substring-search zsh-syntax-highlighting"
    local omz_list=(
        "export EDITOR=\"nano\""
        "export GPG_TTY=\$(tty)"
        ${ZSH_EXTRA_EXPORTS[@]+"${ZSH_EXTRA_EXPORTS[@]}"}
        "export PATH=\"${DEFAULT_PATH}:\$PATH\""
        "export SSH_AUTH_SOCK=\"\$(gpgconf --list-dirs agent-ssh-socket)\" && gpgconf --launch gpg-agent && gpg-connect-agent updatestartuptty /bye > \"/dev/null\" 2>&1"
        "export ZSH=\"\$HOME/.oh-my-zsh\""
        "function proxy_off(){ unset all_proxy; unset ftp_proxy; unset http_proxy; unset https_proxy; unset rsync_proxy; unset no_proxy }"
        "function proxy_on(){ export all_proxy=\"${proxy_url}\"; export ftp_proxy=\"${proxy_url}\"; export http_proxy=\"${proxy_url}\"; export https_proxy=\"${proxy_url}\"; export rsync_proxy=\"${proxy_url}\"; export no_proxy=\"${no_proxy}\" }"
        "plugins=(${ZSH_BUILD_IN_PLUGINS} ${external_plugins})"
        "ZSH_CACHE_DIR=\"\$ZSH/cache\""
        "ZSH_CUSTOM=\"\$ZSH/custom\""
        "ZSH_THEME=\"${ZSH_THEME:-ys}\""
        "DISABLE_AUTO_UPDATE=\"true\""
        "DISABLE_UPDATE_PROMPT=\"true\""
        "UPDATE_ZSH_DAYS=\"7\""
        "ZSH_COMPDUMP=\"\$ZSH_CACHE_DIR/.zcompdump\""
        "ZSH_DISABLE_COMPFIX=\"false\""
        "CASE_SENSITIVE=\"true\""
        "COMPLETION_WAITING_DOTS=\"true\""
        "DISABLE_AUTO_TITLE=\"false\""
        "DISABLE_LS_COLORS=\"false\""
        "DISABLE_MAGIC_FUNCTIONS=\"true\""
        "DISABLE_UNTRACKED_FILES_DIRTY=\"false\""
        "ENABLE_CORRECTION=\"true\""
        "HIST_STAMPS=\"yyyy-mm-dd\""
        "HYPHEN_INSENSITIVE=\"false\""
        "ZSH_THEME_RANDOM_QUIET=\"true\""
        "ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE=\"bg=250,fg=238,bold,underline\""
        "ZSH_AUTOSUGGEST_STRATEGY=(match_prev_cmd history completion)"
        "ZSH_AUTOSUGGEST_USE_ASYNC=\"true\""
        "source \"\$ZSH/oh-my-zsh.sh\""
    )
    if [ "${ZSH_TRAPEXIT:-false}" = "true" ]; then
        omz_list+=('TRAPEXIT() { rm -rf ~/.zsh_history(N) ~/.ssh/known_hosts*(N) }')
    fi
    printf '%s\n' "${omz_list[@]}" > "${ZSH_HOME}/.zshrc"
    if [ -n "${ZSH_OWNER:-}" ]; then
        chown "$ZSH_OWNER" "${ZSH_HOME}/.zshrc"
    fi
}

ConfigureZsh() {
    HaveCommand zsh || return 0
    [ -d "${ZSH_HOME}/.oh-my-zsh" ] || return 0
    GenerateCommandPath
    GenerateOMZProfile
}

InstallOhMyZsh() {
    HaveCommand git || Die "git is required to install oh-my-zsh"
    local plugin_list=(
        "zsh-autosuggestions"
        "zsh-completions"
        "zsh-history-substring-search"
        "zsh-syntax-highlighting"
    )
    local omz_dir="${OMZ_HOME}/.oh-my-zsh"
    BackupPath "$omz_dir"
    RunLogged git clone --depth=1 "${GHPROXY_URL:-}https://github.com/ohmyzsh/ohmyzsh.git" "$omz_dir"
    local plugin
    for plugin in "${plugin_list[@]}"; do
        RunLogged git clone --depth=1 "${GHPROXY_URL:-}https://github.com/zsh-users/${plugin}.git" "${omz_dir}/custom/plugins/${plugin}"
    done
    # Single quotes are intentional: this script is generated, not expanded here.
    # shellcheck disable=SC2016
    local plugin_upgrade_list=(
        '#!/bin/bash'
        'plugin_list=($(ls "$HOME/.oh-my-zsh/custom/plugins" | grep -v "^example$"))'
        'for plugin_list_task in "${!plugin_list[@]}"; do'
        "    rm -rf \"\$HOME/.oh-my-zsh/custom/plugins/\${plugin_list[\$plugin_list_task]}\" && git clone --depth=1 \"${GHPROXY_URL:-}https://github.com/zsh-users/\${plugin_list[\$plugin_list_task]}.git\" \"\$HOME/.oh-my-zsh/custom/plugins/\${plugin_list[\$plugin_list_task]}\""
        'done'
    )
    printf '%s\n' "${plugin_upgrade_list[@]}" > "${omz_dir}/oh-my-zsh-plugin.sh"
    if [ -n "${OMZ_OWNER:-}" ]; then
        chown -R "$OMZ_OWNER" "$omz_dir"
    fi
}
## Function
# Get System Information
GetSystemInformation() {
    GetCurrentUsername
    HOME_BASE="/var/services/homes/${CURRENT_USERNAME}"
    SetGHProxyDomain
}

# Configure Packages
ConfigurePackages() {
    ConfigureDocker() {
        if HaveCommand synogroup; then
            synogroup --add docker || true
            if [ -S "/var/run/docker.sock" ]; then
                chown root:docker "/var/run/docker.sock"
            fi
            synogroup --member docker "$CURRENT_USERNAME"
        fi
        # Registry mirrors for Container Manager / Docker: only the
        # registry-mirrors value is rewritten in dockerd.json - everything
        # else (data-root, the DSM "db" log-driver, storage-driver) stays as
        # the package shipped it. An empty DOCKER_REGISTRY_MIRRORS keeps the
        # file untouched.
        if [ "${#DOCKER_REGISTRY_MIRRORS[@]}" -eq 0 ]; then
            LogInfo "DOCKER_REGISTRY_MIRRORS empty; dockerd.json left unchanged"
            return 0
        fi
        local dockerd_conf="" conf_candidate pkg_name mirrors_json="[" entry sep=""
        for conf_candidate in \
            "/var/packages/ContainerManager/etc/dockerd.json" \
            "/var/packages/Docker/etc/dockerd.json"; do
            if [ -f "$conf_candidate" ]; then
                dockerd_conf="$conf_candidate"
                break
            fi
        done
        if [ -z "$dockerd_conf" ]; then
            LogInfo "Container Manager not installed; skipping registry mirrors"
            return 0
        fi
        for entry in "${DOCKER_REGISTRY_MIRRORS[@]}"; do
            mirrors_json="${mirrors_json}${sep}\"${entry}\""
            sep=","
        done
        mirrors_json="${mirrors_json}]"
        if grep -q '"registry-mirrors"' "$dockerd_conf"; then
            sed -i -E "s|\"registry-mirrors\"[[:space:]]*:[[:space:]]*\[[^]]*\]|\"registry-mirrors\": ${mirrors_json}|" "$dockerd_conf"
        else
            sed -i "s|^\{|{\"registry-mirrors\": ${mirrors_json}, |" "$dockerd_conf"
        fi
        pkg_name="$(dirname "$(dirname "$dockerd_conf")")"
        pkg_name="${pkg_name##*/}"
        synopkg restart "$pkg_name" > /dev/null 2>&1 || LogWarn "restart ${pkg_name} failed: mirrors apply at the next restart"
        LogInfo "registry mirrors set in ${dockerd_conf}"
    }
    ConfigureOpenSSH() {
        HaveCommand ssh-keygen || return 0
        local user_ssh="${HOME_BASE}/.ssh"
        InitUserSSHDir "$user_ssh" "${CURRENT_USERNAME}@$(hostname)" "${CURRENT_USERNAME}:users"
        if [ -f "${GPG_HOME}/authorized_keys" ]; then
            mv "${GPG_HOME}/authorized_keys" "${user_ssh}/authorized_keys"
            chown "${CURRENT_USERNAME}:users" "${user_ssh}/authorized_keys"
            chmod 600 "${user_ssh}/authorized_keys"
        fi
    }
    ConfigurePing() {
        HaveCommand setcap || return 0
        HaveCommand ping || return 0
        setcap 'cap_net_raw+ep' "$(command -v ping)"
    }

    GPG_HOME="${HOME_BASE}/.gnupg"
    GPG_KEYSERVER="hkp://keyserver.ubuntu.com"
    GPG_PINENTRY=""
    GPG_HOME_OWNER="${CURRENT_USERNAME}:users"
    ZSH_HOME="$HOME_BASE"
    ZSH_OWNER="${CURRENT_USERNAME}:users"
    ZSH_PATHS=("/bin" "/sbin" "/usr/bin" "/usr/sbin" "/usr/local/bin" "/usr/local/sbin" "/usr/syno/bin" "/usr/syno/sbin")
    ZSH_EXTRA_EXPORTS=("export DEBIAN_FRONTEND=\"noninteractive\"")
    ZSH_TRAPEXIT="true"

    RunStep "ConfigureDocker" ConfigureDocker
    RunStep "ConfigureGit" ConfigureGit
    RunStep "ConfigureGPG" ConfigureGPG
    RunStep "ConfigureOpenSSH" ConfigureOpenSSH
    RunStep "ConfigurePing" ConfigurePing
    RunStep "ConfigureZsh" ConfigureZsh
}

# Configure System
ConfigureSystem() {
    ConfigureDefaultShell() {
        HaveCommand zsh || return 0
        local zsh_path
        zsh_path=$(command -v zsh)
        local profile_list=(
            "if [[ -x ${zsh_path} ]]; then"
            "    export SHELL=${zsh_path}"
            "    exec ${zsh_path}"
            "fi"
        )
        printf '%s\n' "${profile_list[@]}" > "${HOME_BASE}/.profile"
    }
    RunStep "ConfigureDefaultShell" ConfigureDefaultShell
}

# Merge PKG_SOURCES into the Package Center feeds file. The file is a flat
# JSON array of {"feed":url,"name":name} objects, so plain string surgery
# with URL dedupe is enough - no JSON tooling required. Existing feeds are
# kept; Package Center picks the file up on its next refresh.
ConfigurePkgSources() {
    HaveCommand synopkg || return 0
    local feeds_file="/usr/syno/etc/packages/feeds"
    mkdir -p "$(dirname "$feeds_file")"
    local existing="" new_entries="" entry name url
    if [ -f "$feeds_file" ]; then
        existing="$(cat "$feeds_file")"
    fi
    for entry in "${PKG_SOURCES[@]}"; do
        name="${entry%%|*}"
        url="${entry#*|}"
        case "$existing" in
            *"$url"*) continue ;; # already configured
        esac
        entry="{\"feed\":\"${url}\",\"name\":\"${name}\"}"
        if [ -n "$new_entries" ]; then
            new_entries="${new_entries},${entry}"
        else
            new_entries="$entry"
        fi
    done
    if [ -z "$new_entries" ]; then
        LogInfo "package sources already configured"
        return 0
    fi
    case "$existing" in
        "") printf '[%s]\n' "$new_entries" > "$feeds_file" ;;
        "["*"]")
            # splice into the existing array: drop the outer brackets, keep
            # whatever is inside, and append after a comma
            existing="${existing#\[}"
            existing="${existing%\]}"
            printf '[%s,%s]\n' "$existing" "$new_entries" > "$feeds_file"
            ;;
        *)
            BackupPath "$feeds_file"
            printf '[%s]\n' "$new_entries" > "$feeds_file"
            LogWarn "unrecognized feeds content: replaced (old file backed up)"
            ;;
    esac
    # Best-effort catalog refresh; otherwise Package Center fetches it on the
    # next open.
    RunLogged synopkg update || LogWarn "feed refresh deferred: open Package Center once to pick up new sources"
    LogInfo "package sources merged into ${feeds_file}"
}

# Install the PKG_PACKAGES ids from the configured feeds. Packages keep
# their default autostart; there is no synopkg on/off on DSM 7.
InstallPkgPackages() {
    HaveCommand synopkg || return 0
    local pkg
    for pkg in "${PKG_PACKAGES[@]}"; do
        if RunLogged synopkg install_from_server "$pkg"; then
            LogInfo "package installed: ${pkg}"
        else
            LogWarn "synopkg install_from_server ${pkg} failed: check the feed or the package id"
        fi
    done
}

# Install Custom Packages
InstallCustomPackages() {
    OMZ_HOME="$HOME_BASE"
    OMZ_OWNER="${CURRENT_USERNAME}:users"
    RunStep "ConfigurePkgSources" ConfigurePkgSources
    RunStep "InstallPkgPackages" InstallPkgPackages
    RunStep "InstallOhMyZsh" InstallOhMyZsh
}

## Process
# Call ShowBanner (prints the startup banner before anything else runs)
ShowBanner
RequireRoot
# Call InitRun (starts the run log first, before anything else logs)
InitRun
# Call GetSystemInformation (always runs: later steps need its globals)
GetSystemInformation
# Call InstallCustomPackages
InstallCustomPackages
# Call ConfigureSystem
ConfigureSystem
# Call ConfigurePackages
ConfigurePackages
RenderProgress "complete"
