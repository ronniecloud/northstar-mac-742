#!/bin/bash
# keep-alive.sh - Keep session alive and show countdown

set -e

# Duration in hours (default 2)
DURATION_HOURS="${DURATION_HOURS:-2}"
KEEPALIVE_INTERVAL="${KEEPALIVE_INTERVAL:-300}" # Log heartbeat every 5 minutes
WATCHDOG_INTERVAL="${WATCHDOG_INTERVAL:-15}"   # Check RustDesk health every 15 seconds
WARNING_15MIN="${WARNING_15MIN:-true}"
WARNING_5MIN="${WARNING_5MIN:-true}"

# Prevent macOS display/system sleep AND App Nap from freezing RustDesk + QEMU/OpenWrt mid-session
sudo pmset -a sleep 0 displaysleep 0 disksleep 0 standby 0 autopoweroff 0 powernap 0 >/dev/null 2>&1 || true
defaults write com.carriez.RustDesk NSAppSleepDisabled -bool YES 2>/dev/null || true
defaults write NSGlobalDomain NSAppSleepDisabled -bool YES 2>/dev/null || true
caffeinate -dimsu -w $$ >/dev/null 2>&1 &

# Calculate end time
DURATION_SECONDS=$((DURATION_HOURS * 3600))
START_TIME=$(date +%s)
END_TIME=$((START_TIME + DURATION_SECONDS))

RUSTDESK_CLI="/Applications/RustDesk.app/Contents/MacOS/RustDesk"
if [ ! -x "${RUSTDESK_CLI}" ]; then
    RUSTDESK_CLI="/Applications/RustDesk.app/Contents/MacOS/rustdesk"
fi
ZOMBIE_STRIKES=0

respawn_rustdesk() {
    local reason="$1"
    echo ""
    echo "🔄 RustDesk recovery (${reason}) — respawning at $(date '+%H:%M:%S')"
    pkill -if "RustDesk.app/Contents/MacOS/rustdesk" >/dev/null 2>&1 || true
    sleep 2
    nohup "${RUSTDESK_CLI}" >/tmp/rustdesk.log 2>&1 &
    sleep 6
    if pgrep -if "RustDesk.app/Contents/MacOS/rustdesk" >/dev/null 2>&1; then
        if [ -n "${RUSTDESK_PASSWORD:-}" ]; then
            "${RUSTDESK_CLI}" --password "${RUSTDESK_PASSWORD}" >/dev/null 2>&1 || true
        fi
        ZOMBIE_STRIKES=0
        echo "🔄 RustDesk respawned OK (ID: $("${RUSTDESK_CLI}" --get-id 2>/dev/null || echo unknown))"
    else
        echo "⚠️ RustDesk respawn attempt failed"
    fi
}

# RustDesk watchdog: respawns both on crash AND if the process goes zombie (no network sockets
# when idle, which leaves the remote user stuck on "target device is offline").
ensure_rustdesk() {
    local pids
    pids=$(pgrep -if "RustDesk.app/Contents/MacOS/rustdesk" 2>/dev/null | tr '\n' ',' | sed 's/,$//')
    if [ -z "$pids" ]; then
        respawn_rustdesk "process exited"
        return
    fi

    # Never touch RustDesk while an active client TCP session is ESTABLISHED
    local sock_info
    sock_info=$(lsof -nP -a -p "$pids" -i 2>/dev/null || true)
    if echo "$sock_info" | grep -q "ESTABLISHED"; then
        ZOMBIE_STRIKES=0
        return
    fi

    # Healthy idle RustDesk always holds at least one UDP/TCP socket for rendezvous heartbeat
    local sock_count
    sock_count=$(echo "$sock_info" | grep -cE "UDP|TCP" || true)
    if [ "${sock_count:-0}" -eq 0 ]; then
        ZOMBIE_STRIKES=$((ZOMBIE_STRIKES + 1))
        if [ "$ZOMBIE_STRIKES" -ge 3 ]; then
            respawn_rustdesk "zombie process (0 network sockets for 45s)"
        fi
    else
        ZOMBIE_STRIKES=0
    fi
}

echo ""
echo "⏱️  Session keep-alive started"
echo "   Duration: ${DURATION_HOURS} hour(s)"
echo "   End time: $(date -r ${END_TIME} '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -d @${END_TIME} '+%Y-%m-%d %H:%M:%S')"
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

warned_15min=false
warned_5min=false

while true; do
    CURRENT_TIME=$(date +%s)
    REMAINING=$((END_TIME - CURRENT_TIME))
    
    if [ $REMAINING -le 0 ]; then
        echo ""
        echo "⏰ Session time expired. Shutting down..."
        break
    fi
    
    # RustDesk watchdog: respawn the remote-access app if it crashed
    ensure_rustdesk

    # Calculate human-readable time
    HOURS=$((REMAINING / 3600))
    MINUTES=$(((REMAINING % 3600) / 60))
    SECONDS=$((REMAINING % 60))
    
    # 15 minute warning
    if [ $REMAINING -le 900 ] && [ "$warned_15min" = false ] && [ "$WARNING_15MIN" = "true" ]; then
        echo ""
        echo "⚠️  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo "⚠️  WARNING: Session ends in 15 minutes!"
        echo "⚠️  Save your work and prepare to reconnect if needed."
        echo "⚠️  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo ""
        warned_15min=true
    fi
    
    # 5 minute warning
    if [ $REMAINING -le 300 ] && [ "$warned_5min" = false ] && [ "$WARNING_5MIN" = "true" ]; then
        echo ""
        echo "🚨 ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo "🚨 URGENT: Session ends in 5 minutes!"
        echo "🚨 ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo ""
        warned_5min=true
    fi
    
    # Heartbeat every KEEPALIVE_INTERVAL seconds (while checking RustDesk every WATCHDOG_INTERVAL seconds)
    NOW_ELAPSED=$((CURRENT_TIME - START_TIME))
    if [ $((NOW_ELAPSED % KEEPALIVE_INTERVAL)) -lt "$WATCHDOG_INTERVAL" ]; then
        printf "\r💓 [%02d:%02d:%02d remaining] Session active - $(date '+%H:%M:%S')     \n" $HOURS $MINUTES $SECONDS
    fi
    
    SLEEP_TIME=$((REMAINING < WATCHDOG_INTERVAL ? REMAINING : WATCHDOG_INTERVAL))
    sleep $SLEEP_TIME
done

echo ""
echo "👋 Session ended. Thank you for using GitHub Mac Remote!"
