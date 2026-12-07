#!/bin/bash
# Copyright 2026 Zhijie He
# Licensed under Apache-2.0 WITH Commons-Clause-1.0. See LICENSE.
#
# GENERATED FILE - edit src/ and run ./build.sh to regenerate.
# For a one-off tweak you may edit the Configuration block below.
#
## How to get and use?
# curl "https://source.zhijie.online/ZJDeploy/main/dist/Reinstall.sh" | sudo bash
# wget -qO- "https://source.zhijie.online/ZJDeploy/main/dist/Reinstall.sh" | sudo bash
ZJDEPLOY_STATE_ID="reinstall" # resume state namespace (injected by build.sh)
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
# Configuration - Reinstall (Ubuntu only)
# Knobs for the network reinstall entry script. Runs as root via sudo.
# Override any knob via environment variable before running, e.g.:
#   curl .../dist/Reinstall.sh | sudo REINSTALL_RELEASE='26.04' REINSTALL_PASSWORD='...' bash
# (sudo strips exported variables - the knobs must ride on the sudo bash
# invocation itself, never on the curl side of the pipe.)
# ============================================================================

## Resume / progress
ZJDEPLOY_STEP_TOTAL=6 # must match the RunStep count (lint.sh checks)

## Target system
# Release pinning: defaults to the latest LTS (bump each cycle). Env override
# is allowed but must be one of the LTS releases mapped in GetUbuntuCodename.
REINSTALL_RELEASE="${REINSTALL_RELEASE:-26.04}"
REINSTALL_INSTALLER_PART_SIZE_MB="${REINSTALL_INSTALLER_PART_SIZE_MB:-2048}" # staging partition for the cloud image
REINSTALL_CANCEL="${REINSTALL_CANCEL:-false}" # true = undo a staged reinstall (clears the one-time boot entry) and exit
# Boot mode of the installed system: auto follows the running host; efi/bios
# force it. Forcing efi only makes sense when the firmware supports UEFI -
# on a CSM-booted host the installer cannot write NVRAM, so the firmware
# must be switched to UEFI boot by hand after the reboot.
REINSTALL_BOOT_MODE="${REINSTALL_BOOT_MODE:-auto}"

## Installer bootstrap (Alpine netboot files run the install after reboot)
REINSTALL_CONFHOME="${REINSTALL_CONFHOME:-https://source.zhijie.online/ZJDeploy/main/src/platforms/reinstall}" # trans.sh location
# One mirror for both trees (alpine + ubuntu-cloud-images); http because
# the installer clock may be unsynced (TLS would fail). NJU serves both
# without redirects - CERNET now 302s everything to third parties.
REINSTALL_MIRROR="${REINSTALL_MIRROR:-http://mirror.nju.edu.cn}"

## Identity of the freshly installed system
REINSTALL_PASSWORD="${REINSTALL_PASSWORD:-}" # empty -> generate one (printed) or key-only
REINSTALL_SSH_KEYS="${REINSTALL_SSH_KEYS:-}" # authorized_keys content, or a file path; empty -> reuse this host's root keys
CUSTOM_HOSTNAME="${CUSTOM_HOSTNAME:-}" # explicit hostname; empty -> mint a random 12-hex name (never the image default)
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
## Function
# Reinstall this Ubuntu machine to a fresh Ubuntu release after reboot.
# Phase 1 (this script): collect facts, stage an Alpine netboot installer in
# the initramfs, queue a one-time GRUB entry. The actual install runs in
# phase 2 (src/platforms/reinstall/trans.sh) after the reboot. Only the Ubuntu family
# is supported as the source system.

GetUbuntuCodename() {
    # LTS releases only.
    case "$1" in
        20.04) UBUNTU_CODENAME="focal" ;;
        22.04) UBUNTU_CODENAME="jammy" ;;
        24.04) UBUNTU_CODENAME="noble" ;;
        26.04) UBUNTU_CODENAME="resolute" ;;
        *) Die "unsupported Ubuntu release: $1 (supported LTS: 20.04 22.04 24.04 26.04)" ;;
    esac
}

MaskFromPrefix() {
    # /19 -> 255.255.224.0 (dotted quad for the ip= boot parameter).
    local bits="${1:-24}" full out="" i
    case "$bits" in '' | *[!0-9]*) bits=24 ;; esac
    [ "$bits" -le 32 ] || bits=32
    full=$(( (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF ))
    for i in 24 16 8 0; do
        out="${out}.$(( (full >> i) & 255 ))"
    done
    printf '%s\n' "${out#.}"
}

# CheckReinstallEnvironment
# Only Debian/Ubuntu hosts with apt, grub and a supported architecture.
CheckReinstallEnvironment() {
    HaveCommand apt || Die "only Ubuntu/Debian hosts are supported (apt not found)"
    GetOSArchitecture
    HaveCommand grub-reboot || Die "grub-reboot not found; this tool expects a GRUB-booted Ubuntu host"
    [ -d /boot/grub ] || Die "/boot/grub not found; this tool expects a GRUB-booted Ubuntu host"
    HaveCommand openssl || apt-get install -qy openssl
    HaveCommand cpio || apt-get install -qy cpio
    if [ "$(free -m | awk '/^Mem:/ {print $2}')" -lt 1024 ]; then
        LogWarn "less than 1 GiB RAM; the installer may be slow or fail"
    fi
    free_mb=$(df -Pm / | awk 'NR==2 {print $4}')
    if [ "$free_mb" -lt 512 ]; then
        Die "less than 512 MiB free on / ; needed for the Alpine netboot files"
    fi
    LogInfo "architecture: ${OS_ARCHITECTURE}, firmware: $([ -d /sys/firmware/efi ] && echo efi || echo bios)"
}

# CollectReinstallFacts
# Network facts are replayed into the new system via netplan; the boot disk is
# located by partition-table UUID so the installer cannot pick the wrong disk.
CollectReinstallFacts() {
    MGMT_IFACE=$(ip -4 route show default | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
    [ -n "$MGMT_IFACE" ] || Die "no default IPv4 route found"
    MGMT_MAC=$(cat "/sys/class/net/${MGMT_IFACE}/address")
    MGMT_IPV4=$(ip -4 addr show "$MGMT_IFACE" scope global | awk '/inet / {print $2; exit}')
    MGMT_IPV4_GW=$(ip -4 route show default | awk '$1 == "default" && $2 == "via" {print $3; exit}')
    MGMT_IPV6=$(ip -6 addr show "$MGMT_IFACE" scope global 2>/dev/null | awk '/inet6/ && !/temporary/ {print $2; exit}')
    MGMT_IPV6_GW=$(ip -6 route show default 2>/dev/null | awk '$1 == "default" && $2 == "via" {print $3; exit}')
    DNS_SERVERS=$(awk '/^nameserver/ {print $2}' /etc/resolv.conf | grep -v '^127\.' | head -n 3 | paste -sd, -)
    [ -n "$DNS_SERVERS" ] || DNS_SERVERS="223.5.5.5,223.6.6.6"

    root_source=$(findmnt -no SOURCE /)
    REINSTALL_DISK="/dev/$(lsblk -no PKNAME "$root_source" | head -n 1)"
    [ -b "$REINSTALL_DISK" ] || Die "could not resolve the boot disk from ${root_source}"
    # head -1: some lsblk versions repeat the parent PTUUID on every tree
    # row, and the raw multiline value once split the grub linux line into
    # three lines - grub then executed the bare disk UUID as a command.
    MAIN_DISK_PTSIGN=$(lsblk -no PTUUID "$REINSTALL_DISK" | head -n 1)
    [ -n "$MAIN_DISK_PTSIGN" ] || Die "disk ${REINSTALL_DISK} has no partition table signature"

    # modloop provides the kernel modules (nbd, filesystems) inside Alpine.
    if HaveCommand systemd-detect-virt && systemd-detect-virt -c -v > /dev/null 2>&1; then
        ALPINE_FLAVOUR="virt"
    elif HaveCommand virt-what && [ -n "$(virt-what)" ]; then
        ALPINE_FLAVOUR="virt"
    else
        ALPINE_FLAVOUR="lts"
    fi
    # A fresh machine deserves a fresh name: the cloud image default
    # ("ubuntu") is never an identity. CUSTOM_HOSTNAME overrides. The mint
    # is inlined (same shape as MintRandomHostname in the debian module):
    # the reinstall build carries no module files, only core.sh.
    REINSTALL_HOSTNAME="${CUSTOM_HOSTNAME:-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')}"
    LogInfo "management NIC ${MGMT_IFACE} (${MGMT_IPV4:-dhcp}), disk ${REINSTALL_DISK}, alpine flavour ${ALPINE_FLAVOUR}"
    LogInfo "new hostname: ${REINSTALL_HOSTNAME}"
}

# PrepareReinstallCredentials
# Password: env override, or generated (printed once). Keys: env override, or
# this host's existing root authorized_keys. Key-only installs lock the root
# password inside the new system.
PrepareReinstallCredentials() {
    REINSTALL_CREDENTIALS_MODE=""
    if [ -n "$REINSTALL_SSH_KEYS" ] && [ -f "$REINSTALL_SSH_KEYS" ]; then
        SSH_KEYS_CONTENT=$(cat "$REINSTALL_SSH_KEYS")
    elif [ -n "$REINSTALL_SSH_KEYS" ]; then
        SSH_KEYS_CONTENT="$REINSTALL_SSH_KEYS"
    elif [ -f /root/.ssh/authorized_keys ] && [ -s /root/.ssh/authorized_keys ]; then
        SSH_KEYS_CONTENT=$(cat /root/.ssh/authorized_keys)
        LogInfo "reusing the existing /root/.ssh/authorized_keys in the new system"
    else
        SSH_KEYS_CONTENT=""
    fi
    if [ -n "$REINSTALL_PASSWORD" ]; then
        REINSTALL_PASSWORD_HASH=$(printf '%s' "$REINSTALL_PASSWORD" | openssl passwd -6 -stdin)
        REINSTALL_CREDENTIALS_MODE="password"
    else
        REINSTALL_PASSWORD=$(MintRandomPassword)
        REINSTALL_PASSWORD_HASH=$(printf '%s' "$REINSTALL_PASSWORD" | openssl passwd -6 -stdin)
        REINSTALL_CREDENTIALS_MODE="generated-password"
        RecordCredential REINSTALL_PASSWORD "$REINSTALL_PASSWORD"
        LogWarn "no REINSTALL_PASSWORD given; generated: ${REINSTALL_PASSWORD} (stored in ${ZJDEPLOY_STATE_DIR}/credentials.txt)"
    fi
}

# DownloadInstallerFiles
# Alpine netboot kernel/initrd/modloop plus the phase-2 installer script.
DownloadInstallerFiles() {
    GetUbuntuCodename "$REINSTALL_RELEASE"
    # One mirror, both trees; http so an unsynced installer clock cannot
    # break the download (see REINSTALL_MIRROR in the config block).
    ALPINE_MIRROR="${REINSTALL_MIRROR}/alpine"
    IMAGE_MIRROR="${REINSTALL_MIRROR}/ubuntu-cloud-images"
    case "$OS_ARCHITECTURE" in
        amd64) ALPINE_ARCH="x86_64" ;;
        arm64) ALPINE_ARCH="aarch64" ;;
    esac
    # latest-stable is a mirror symlink that always tracks the newest
    # release - no version detection needed.
    ALPINE_BASE="${ALPINE_MIRROR}/latest-stable/releases/${ALPINE_ARCH}/netboot"
    # The CERNET mirror carries the <codename>/current/ tree only (no
    # releases/), with codename-based filenames.
    REINSTALL_CLOUD_IMAGE="${IMAGE_MIRROR}/${UBUNTU_CODENAME}/current/${UBUNTU_CODENAME}-server-cloudimg-${OS_ARCHITECTURE}.img"
    ALPINE_REPO="${ALPINE_MIRROR}/latest-stable/main"

    LogInfo "downloading the alpine kernel (${ALPINE_FLAVOUR})"
    curl -fL -o /reinstall-vmlinuz "${ALPINE_BASE}/vmlinuz-${ALPINE_FLAVOUR}"
    LogInfo "downloading the alpine initramfs"
    curl -fL -o /reinstall-initrd "${ALPINE_BASE}/initramfs-${ALPINE_FLAVOUR}"
    LogInfo "downloading the phase-2 installer script"
    curl -fsSL -o /reinstall-trans.sh "${REINSTALL_CONFHOME}/trans.sh"
    [ -s /reinstall-trans.sh ] || Die "failed to download the installer script from ${REINSTALL_CONFHOME}/trans.sh"
    for file in /reinstall-vmlinuz /reinstall-initrd; do
        [ -s "$file" ] || Die "failed to download ${file}"
    done
    LogInfo "staged alpine latest-stable (${ALPINE_FLAVOUR}) and Ubuntu ${REINSTALL_RELEASE} (${UBUNTU_CODENAME}) cloud image"
}

# BuildInstallerInitrd
# Unpack the Alpine initramfs, drop in trans.sh plus /configs, and patch the
# initramfs init to copy them into the RAM system before switch_root; the
# installer then runs via the OpenRC local service.
BuildInstallerInitrd() {
    workdir="/tmp/reinstall-initrd.zjdeploy"
    rm -rf "$workdir"
    mkdir -p "$workdir"
    # The unpacked tree and the built image both carry the password hash;
    # keep them away from other local users until the reboot consumes them.
    chmod 700 "$workdir"
    zcat /reinstall-initrd | cpio -idm -D "$workdir" > /dev/null 2>&1
    if [ ! -f "$workdir/init" ]; then
        Die "unexpected initramfs layout: no init script found"
    fi
    if ! grep -q '^exec switch_root' "$workdir/init"; then
        Die "could not find the switch_root call in the alpine init; aborting"
    fi
    mkdir -p "$workdir/configs"
    printf 'root:%s\n' "$REINSTALL_PASSWORD_HASH" > "$workdir/configs/password"
    if [ -n "$SSH_KEYS_CONTENT" ]; then
        printf '%s\n' "$SSH_KEYS_CONTENT" > "$workdir/configs/ssh_keys"
    fi
    cp /reinstall-trans.sh "$workdir/trans.sh"
    chmod +x "$workdir/trans.sh"
    awk '
        # Inject BEFORE the exec line: exec replaces the init process, so
        # anything printed after it would never run.
        /^exec switch_root/ && !injected {
            print "mkdir -p /sysroot/etc/local.d /sysroot/etc/runlevels/default"
            print "cp /trans.sh /sysroot/etc/local.d/trans.start"
            print "chmod +x /sysroot/etc/local.d/trans.start"
            print "cp -r /configs /sysroot/etc/configs"
            print "ln -sf /etc/init.d/local /sysroot/etc/runlevels/default/local"
            injected = 1
        }
        { print }
    ' "$workdir/init" > "$workdir/init.zjdeploy"
    mv "$workdir/init.zjdeploy" "$workdir/init"
    chmod +x "$workdir/init"
    (cd "$workdir" && find . | cpio -o -H newc -R 0:0 | gzip -1) > /reinstall-initrd
    chmod 600 /reinstall-initrd
    rm -rf "$workdir" /reinstall-trans.sh
    LogInfo "installer initramfs built with trans.sh and credentials baked in"
}

# InstallBootEntry
# Queue a one-time GRUB boot into the installer; the next reboot wipes the
# disk, so nothing of the host setup survives beyond this script.
InstallBootEntry() {
    if grep -q '^GRUB_DEFAULT=' /etc/default/grub; then
        sed -i 's/^GRUB_DEFAULT=.*/GRUB_DEFAULT=saved/' /etc/default/grub
    else
        printf '%s\n' 'GRUB_DEFAULT=saved' >> /etc/default/grub
    fi
    grub-mkconfig -o /boot/grub/grub.cfg > /dev/null

    cmdline="quiet"
    # Alpine netboot bootstrap - without these the initramfs has no
    # network, cannot fetch alpine-base nor the modloop (the nbd and
    # filesystem modules live in it) and panics with "can't execute /sbin/init".
    # ip= follows nfsroot.txt: client:server:gateway:netmask:hostname:
    # device:autoconf:dns0:dns1:ntp.
    cmdline="${cmdline} modules=loop,squashfs,sd-mod,usb-storage"
    cmdline="${cmdline} alpine_repo=${ALPINE_REPO}"
    cmdline="${cmdline} modloop=${ALPINE_BASE}/modloop-${ALPINE_FLAVOUR}"
    if [ -n "$MGMT_IPV4" ]; then
        dns1="${DNS_SERVERS%%,*}"
        dns2="${DNS_SERVERS#*,}"
        dns2="${dns2%%,*}"
        cmdline="${cmdline} ip=${MGMT_IPV4%%/*}::${MGMT_IPV4_GW}:$(MaskFromPrefix "${MGMT_IPV4#*/}")::::${dns1}:${dns2}:"
    else
        cmdline="${cmdline} ip=dhcp"
    fi
    cmdline="${cmdline} extra_img=${REINSTALL_CLOUD_IMAGE}"
    cmdline="${cmdline} extra_repo=${ALPINE_REPO}"
    cmdline="${cmdline} extra_hostname=${REINSTALL_HOSTNAME}"
    cmdline="${cmdline} extra_mac=${MGMT_MAC}"
    cmdline="${cmdline} extra_iface=${MGMT_IFACE}"
    cmdline="${cmdline} extra_disk=${MAIN_DISK_PTSIGN}"
    cmdline="${cmdline} extra_arch=${OS_ARCHITECTURE}"
    cmdline="${cmdline} extra_codename=${UBUNTU_CODENAME}"
    cmdline="${cmdline} extra_partsize=${REINSTALL_INSTALLER_PART_SIZE_MB}"
    # Boot mode: auto follows the running host; efi/bios force it (only
    # sane when the firmware actually supports the chosen mode - a forced
    # efi on a CSM-booted host skips NVRAM registration, see trans.sh).
    case "${REINSTALL_BOOT_MODE:-auto}" in
        auto) extra_efi=$([ -d /sys/firmware/efi ] && echo 1 || echo 0) ;;
        efi) extra_efi=1 ;;
        bios) extra_efi=0 ;;
        *) Die "REINSTALL_BOOT_MODE must be auto, efi or bios" ;;
    esac
    cmdline="${cmdline} extra_efi=${extra_efi}"
    if [ -n "$MGMT_IPV4" ]; then
        cmdline="${cmdline} extra_ipv4=${MGMT_IPV4} extra_ipv4_gw=${MGMT_IPV4_GW}"
    fi
    if [ -n "$MGMT_IPV6" ]; then
        cmdline="${cmdline} extra_ipv6=${MGMT_IPV6}"
        [ -n "$MGMT_IPV6_GW" ] && cmdline="${cmdline} extra_ipv6_gw=${MGMT_IPV6_GW}"
    fi
    cmdline="${cmdline} extra_dns=${DNS_SERVERS}"
    # Never let a mangled fact smuggle a newline into the grub script - a
    # split linux line makes grub execute the raw disk UUID as a command.
    cmdline=$(printf '%s' "$cmdline" | tr '\n' ' ')

    {
        printf '%s\n' 'menuentry "ZJDeploy Reinstall" --id zjdeploy-reinstall {'
        printf '%s\n' '    search --no-floppy --file --set=root /reinstall-vmlinuz'
        printf '%s\n' "    linux /reinstall-vmlinuz ${cmdline}"
        printf '%s\n' '    initrd /reinstall-initrd'
        printf '%s\n' '}'
    } > /boot/grub/custom.cfg
    grub-reboot "ZJDeploy Reinstall"
    LogInfo "one-time boot entry installed; next reboot starts the reinstall"
}

RenderSummary() {
    # A fully-resumed run skips every step, so the globals the summary
    # quotes (codename, disk, credentials) were never set in this run -
    # and under set -u the old lines aborted the script outright.
    if [ -z "${UBUNTU_CODENAME:-}" ]; then
        LogInfo "all steps already complete; the staged reinstall starts on the next reboot"
        return 0
    fi
    LogSeparator
    LogInfo "reinstall prepared: Ubuntu ${REINSTALL_RELEASE} (${UBUNTU_CODENAME}) on ${REINSTALL_DISK}"
    # Fixed-width labels keep every value in one column.
    summary_kv() {
        LogInfo "$(printf '%-16s %s' "$1:" "$2")"
    }
    summary_kv "new hostname" "${REINSTALL_HOSTNAME} (random)"
    summary_kv "login" "root"
    case "$REINSTALL_CREDENTIALS_MODE" in
        generated-password) summary_kv "password" "${REINSTALL_PASSWORD} (generated)" ;;
        password) summary_kv "password" "the value you passed in REINSTALL_PASSWORD" ;;
        *) summary_kv "password" "locked (key-only login)" ;;
    esac
    if [ -n "$SSH_KEYS_CONTENT" ]; then
        summary_kv "ssh keys" "installed to /root/.ssh/authorized_keys"
    fi
    summary_kv "network" "${MGMT_IPV4:-dhcp4} on ${MGMT_IFACE} (mac ${MGMT_MAC})"
    summary_kv "reboot" "reboot"
    LogSeparator
}

# CancelReinstall
# Undo a staged reinstall: clear the one-time GRUB boot entry, drop the
# installer menu entry and staged files, and reset the resume state so a
# later run starts fresh (same idea as the `reset` subcommand of
# bin456789/reinstall). Run with REINSTALL_CANCEL=true before rebooting.
CancelReinstall() {
    if HaveCommand grub-editenv && [ -f /boot/grub/grubenv ]; then
        grub-editenv /boot/grub/grubenv unset next_entry || true
    fi
    rm -f /boot/grub/custom.cfg /reinstall-vmlinuz /reinstall-initrd
    rm -f "$(GetStateFile)"
    LogInfo "staged reinstall cancelled; the host boots its default entry again"
}

## Process
# Call ShowBanner (prints the startup banner before anything else runs)
ShowBanner
RequireRoot
if [ "${REINSTALL_CANCEL:-false}" = "true" ]; then
    CancelReinstall
    exit 0
fi
InitRun
RunStep "CheckReinstallEnvironment" CheckReinstallEnvironment
RunStep "CollectReinstallFacts" CollectReinstallFacts
RunStep "PrepareReinstallCredentials" PrepareReinstallCredentials
RunStep "DownloadInstallerFiles" DownloadInstallerFiles
RunStep "BuildInstallerInitrd" BuildInstallerInitrd
RunStep "InstallBootEntry" InstallBootEntry
RenderSummary
RenderProgress "complete"
rm -f /tmp/*.zjdeploy > /dev/null 2>&1 || true
