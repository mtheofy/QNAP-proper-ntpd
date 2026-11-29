#!/usr/bin/env bash
set -euo pipefail

# Use only QNAP's own system tools, so the script behaves the same whether it is run
# by hand or from autorun.sh (packages such as Entware or Container Station put their
# own versions of common commands earlier in PATH)
export PATH="/bin:/sbin:/usr/bin:/usr/sbin"

#----------------------------------------
# Script to disable QNAP time interference and enable proper NTP sync
#----------------------------------------

# Configuration
TMPCRONTAB="$(mktemp -t qnap-crontab.XXXXXX)"
readonly TMPCRONTAB
# Replace with your NTP servers (LAN or public, e.g. 0.pool.ntp.org). They are tried in
# turn, starting from a random one, until one succeeds.
readonly NTP_SERVERS=("192.168.0.9" "0.pool.ntp.org")
# Replace with the full path where you will store your ntp.conf file
readonly NTP_CONF_SRC="/share/YOURCUSTOMPATH/ntp.conf"
readonly NTP_CONF_DEST="/etc/config/ntp.conf"
# How the hardware clock keeps time: "-l" = local time, "-u" = UTC
readonly HWCLOCK_MODE="-l"
# Seconds to wait after starting ntpd before checking it is still running
readonly NTPD_CHECK_DELAY=5
# Initial ntpdate attempts and the seconds between them (the network may not be up yet at boot)
readonly NTPDATE_ATTEMPTS=6
readonly NTPDATE_RETRY_DELAY=10
# Time-sync programs whose cron jobs get commented out
readonly CRON_TIME_CMDS="hwclock|ntpdate|adjust_time"

# Full paths of the QNAP binaries this script calls
readonly CRONTAB_BIN="/usr/bin/crontab"
readonly DAEMON_MGR_BIN="/sbin/daemon_mgr"
readonly HWCLOCK_BIN="/sbin/hwclock"
readonly NTPDATE_BIN="/sbin/ntpdate"
readonly NTPD_BIN="/usr/sbin/ntpd"
readonly NTPDATED_BIN="/usr/sbin/ntpdated"
readonly CROND_INIT="/etc/init.d/crond.sh"

# Trap to ensure cleanup on exit or interrupt
cleanup() {
    rm -f "$TMPCRONTAB"
}
trap cleanup EXIT

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

die() {
    log "Error: $*" >&2
    exit 1
}

check_prerequisites() {
    log "Checking prerequisites..."

    # Commands called by full path: check those exact paths, since PATH can be minimal at boot
    local bin
    for bin in "$CRONTAB_BIN" "$DAEMON_MGR_BIN" "$HWCLOCK_BIN" "$NTPDATE_BIN" "$NTPD_BIN" "$CROND_INIT"; do
        [[ -x $bin ]] || die "Required executable '$bin' not found or not executable."
    done

    # Commands called via PATH
    local cmd
    for cmd in sed grep cp mkdir dirname tail killall pidof; do
        command -v "$cmd" &>/dev/null || die "Required command '$cmd' not found in PATH."
    done

    ((${#NTP_SERVERS[@]} > 0)) || die "NTP_SERVERS is empty. Set at least one NTP server."
    [[ $HWCLOCK_MODE == "-l" || $HWCLOCK_MODE == "-u" ]] \
        || die "HWCLOCK_MODE must be \"-l\" (local time) or \"-u\" (UTC), got \"$HWCLOCK_MODE\"."

    # Validate the config before touching anything, so a missing file
    # cannot leave the system with all time sync stopped
    [[ -f $NTP_CONF_SRC && -r $NTP_CONF_SRC ]] \
        || die "ntp.conf not found or not readable at '$NTP_CONF_SRC'. Set NTP_CONF_SRC in this script."
    [[ -d $(dirname "$NTP_CONF_DEST") ]] \
        || die "Destination directory for '$NTP_CONF_DEST' does not exist."
}

safely_stop_processes() {
    log "Stopping time-related daemons and killing stray processes..."
    "$DAEMON_MGR_BIN" ntpdated stop "$NTPDATED_BIN" || true
    "$DAEMON_MGR_BIN" ntpd stop "$NTPD_BIN" || true

    killall -q ntpd || true
    killall -q ntpdated || true
    killall -q adjust_time || true
}

disable_cron_time_sync() {
    log "Disabling cron-based time sync jobs..."
    if "$CRONTAB_BIN" -l > "$TMPCRONTAB"; then
        # Only match the program name as a whole word (optionally with a path, e.g. /sbin/hwclock)
        # on uncommented lines, so unrelated jobs that merely contain these words are left alone.
        local pattern="(^|[[:space:];&|/])($CRON_TIME_CMDS)([[:space:];&|]|\$)"
        local count
        count="$(grep -v -E '^[[:space:]]*#' "$TMPCRONTAB" | grep -c -E "$pattern" || true)"
        sed -i -E "/^[[:space:]]*#/!{\\%$pattern%s/^/# /;}" "$TMPCRONTAB"
        log "Commented out $count cron job(s)."
        cp "$TMPCRONTAB" /etc/config/crontab
        "$CRONTAB_BIN" "$TMPCRONTAB"
    else
        log "Warning: Unable to read crontab. Skipping cron update."
    fi
}

# Try every server once, starting from a random one so the load is spread
ntpdate_any_server() {
    local count=${#NTP_SERVERS[@]}
    local start=$((RANDOM % count))
    local i server
    for ((i = 0; i < count; i++)); do
        server="${NTP_SERVERS[$(((start + i) % count))]}"
        log "Syncing system time with NTP server: $server ..."
        # -u: use an unprivileged source port (works even if port 123 is blocked or in use)
        if "$NTPDATE_BIN" -u -b -p 5 -t 2 "$server"; then
            log "NTP sync succeeded via $server"
            return 0
        fi
        log "Warning: NTP sync failed via $server"
    done
    return 1
}

sync_system_and_hwclock() {
    log "Setting system time from hardware clock..."
    if ! "$HWCLOCK_BIN" "$HWCLOCK_MODE" -s; then
        log "Warning: Unable to read hardware clock. Continuing with current system time."
    fi

    local attempt
    for ((attempt = 1; attempt <= NTPDATE_ATTEMPTS; attempt++)); do
        log "NTP sync attempt $attempt/$NTPDATE_ATTEMPTS..."
        if ntpdate_any_server; then
            log "Writing synchronized system time back to hardware clock..."
            "$HWCLOCK_BIN" "$HWCLOCK_MODE" -w || log "Warning: Unable to write hardware clock."
            return 0
        fi
        if ((attempt < NTPDATE_ATTEMPTS)); then
            log "All NTP servers failed, retrying in ${NTPDATE_RETRY_DELAY}s..."
            sleep "$NTPDATE_RETRY_DELAY"
        fi
    done
    log "Warning: NTP sync failed after $NTPDATE_ATTEMPTS attempts. Skipping hwclock write; ntpd will keep trying."
}

# Print the value of the last uncommented "<keyword> <value>" line in the installed ntp.conf
conf_value() {
    sed -n -E "s/^[[:space:]]*$1[[:space:]]+([^[:space:]#]+).*/\\1/p" "$NTP_CONF_DEST" | tail -n 1
}

ensure_dir() {
    if [[ ! -d $1 ]]; then
        log "Creating missing directory: $1"
        mkdir -p "$1"
    fi
}

setup_ntpd() {
    log "Configuring and starting ntpd..."
    cp "$NTP_CONF_SRC" "$NTP_CONF_DEST"

    # ntpd does not create the drift file's or statistics directories, so make sure they exist
    local driftfile statsdir
    driftfile="$(conf_value driftfile)"
    if [[ -n $driftfile ]]; then
        ensure_dir "$(dirname "$driftfile")"
    fi
    statsdir="$(conf_value statsdir)"
    if [[ -n $statsdir ]]; then
        ensure_dir "$statsdir"
    fi

    # -g: allow a large first correction instead of exiting when the clock is >1000s off
    "$DAEMON_MGR_BIN" ntpd start "$NTPD_BIN -g -c $NTP_CONF_DEST"
}

verify_ntpd() {
    log "Waiting ${NTPD_CHECK_DELAY}s to confirm ntpd stays running..."
    sleep "$NTPD_CHECK_DELAY"
    local pid
    if ! pid="$(pidof ntpd)"; then
        die "ntpd is not running after start. Check '$NTP_CONF_DEST' (e.g. run '$NTPD_BIN -n -c $NTP_CONF_DEST' to see errors)."
    fi
    log "ntpd is running (PID: $pid)."
}

restart_crond() {
    log "Restarting cron service..."
    "$CROND_INIT" restart
}

main() {
    if [[ $EUID -ne 0 ]]; then
        die "This script must be run as root (e.g. the QNAP 'admin' account or via autorun.sh)."
    fi

    log "----- Starting QNAP NTP Setup Script -----"
    check_prerequisites
    safely_stop_processes
    disable_cron_time_sync
    sync_system_and_hwclock
    restart_crond
    setup_ntpd
    verify_ntpd
    log "----- NTP Setup Script Completed Successfully -----"
}

main "$@"
