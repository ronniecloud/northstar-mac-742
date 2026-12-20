#!/bin/bash
# setup-rustdesk.sh - Install and configure RustDesk for remote access
# RustDesk is an open-source remote desktop similar to TeamViewer/AnyDesk

set -e

RUSTDESK_VERSION="${RUSTDESK_VERSION:-1.5.3}"
RUSTDESK_PASSWORD="${RUSTDESK_PASSWORD:-}"

echo "🦀 Setting up RustDesk v${RUSTDESK_VERSION}..."

# Generate password if not provided
if [ -z "${RUSTDESK_PASSWORD}" ]; then
    RUSTDESK_PASSWORD=$(openssl rand -base64 12 | tr -dc 'a-zA-Z0-9' | head -c 12)
    echo "::add-mask::${RUSTDESK_PASSWORD}"
    echo "RUSTDESK_PASSWORD=${RUSTDESK_PASSWORD}" >> $GITHUB_ENV
fi

# Detect CPU architecture
ARCH=$(uname -m)
echo "🖥️ Detected architecture: ${ARCH}"

if [ "$ARCH" = "arm64" ]; then
    RUSTDESK_ARCH="aarch64"
elif [ "$ARCH" = "x86_64" ]; then
    RUSTDESK_ARCH="x86_64"
else
    echo "⚠️ Unknown architecture: ${ARCH}, defaulting to aarch64"
    RUSTDESK_ARCH="aarch64"
fi

# Download RustDesk for the correct architecture (or reuse cache)
echo "📦 Downloading RustDesk for ${RUSTDESK_ARCH}..."
CACHE_DIR="${BUILD_DIR:-build}/cache"
mkdir -p "${CACHE_DIR}"
RUSTDESK_DMG="${CACHE_DIR}/rustdesk-${RUSTDESK_VERSION}-${RUSTDESK_ARCH}.dmg"
RUSTDESK_URL="https://github.com/rustdesk/rustdesk/releases/download/${RUSTDESK_VERSION}/rustdesk-${RUSTDESK_VERSION}-${RUSTDESK_ARCH}.dmg"

CACHED_SIZE=$(stat -f%z "${RUSTDESK_DMG}" 2>/dev/null || stat --printf="%s" "${RUSTDESK_DMG}" 2>/dev/null || echo "0")
if [ "${CACHED_SIZE}" -ge 1000000 ]; then
    echo "   ✅ Using cached RustDesk DMG (${CACHED_SIZE} bytes)"
else
    echo "   URL: ${RUSTDESK_URL}"
    curl -fL --retry 3 --retry-delay 2 "${RUSTDESK_URL}" -o "${RUSTDESK_DMG}" --progress-bar
fi

# Verify download
FILE_SIZE=$(stat -f%z "${RUSTDESK_DMG}" 2>/dev/null || stat --printf="%s" "${RUSTDESK_DMG}" 2>/dev/null || echo "0")
echo "   Downloaded: ${FILE_SIZE} bytes"

if [ "${FILE_SIZE}" -lt 1000000 ]; then
    echo "❌ Download failed - file too small (${FILE_SIZE} bytes)"
    echo "   Content of downloaded file:"
    head -c 500 "${RUSTDESK_DMG}" || true
    exit 1
fi

echo "✅ Download complete (${FILE_SIZE} bytes)"

# Mount DMG
echo "📦 Mounting DMG..."
hdiutil attach "${RUSTDESK_DMG}" -nobrowse -quiet || {
    echo "⚠️ First mount attempt failed, retrying..."
    sleep 2
    hdiutil attach "${RUSTDESK_DMG}" -nobrowse -quiet -force
}

sleep 3

# Find and install RustDesk
echo "📦 Installing RustDesk..."
RUSTDESK_VOL=$(ls -d /Volumes/RustDesk* 2>/dev/null | head -1)

if [ -z "$RUSTDESK_VOL" ]; then
    echo "⚠️ Looking for alternative volume names..."
    ls -la /Volumes/
    RUSTDESK_VOL=$(ls -d /Volumes/*ustdesk* 2>/dev/null | head -1)
fi

if [ -n "$RUSTDESK_VOL" ]; then
    echo "   Found volume: $RUSTDESK_VOL"
    ls -la "$RUSTDESK_VOL/"
    
    if [ -d "$RUSTDESK_VOL/RustDesk.app" ]; then
        cp -R "$RUSTDESK_VOL/RustDesk.app" /Applications/
    elif [ -d "$RUSTDESK_VOL"/*.app ]; then
        cp -R "$RUSTDESK_VOL"/*.app /Applications/
    fi
    
    hdiutil detach "$RUSTDESK_VOL" -quiet || true
else
    echo "❌ Could not find RustDesk volume"
    exit 1
fi

# Verify installation
if [ ! -d "/Applications/RustDesk.app" ]; then
    echo "❌ Failed to install RustDesk"
    ls -la /Applications/ | grep -i rust || true
    exit 1
fi

echo "✅ RustDesk installed to /Applications/RustDesk.app"

# Create config directory (macOS RustDesk reads ~/Library/Preferences/com.carriez.RustDesk)
RUSTDESK_CONFIG_DIR="$HOME/Library/Preferences/com.carriez.RustDesk"
RUSTDESK_LEGACY_CONFIG_DIR="$HOME/Library/Application Support/RustDesk"
mkdir -p "${RUSTDESK_CONFIG_DIR}" "${RUSTDESK_LEGACY_CONFIG_DIR}"

# Disable macOS App Nap for RustDesk so background/occluded windows (e.g. behind BlackBird)
# never get throttled or drop their rendezvous heartbeat mid-session.
defaults write com.carriez.RustDesk NSAppSleepDisabled -bool YES 2>/dev/null || true
defaults write NSGlobalDomain NSAppSleepDisabled -bool YES 2>/dev/null || true

# RustDesk stores config in a specific format
# We need to set a permanent password for unattended access
echo "⚙️ Configuring RustDesk..."

# Encode password for RustDesk config (base64) and mask it in logs
ENCODED_PASSWORD=$(echo -n "${RUSTDESK_PASSWORD}" | base64)
echo "::add-mask::${ENCODED_PASSWORD}"

# Create RustDesk2.toml config file in the real macOS Preferences directory
for _cfg_dir in "${RUSTDESK_CONFIG_DIR}" "${RUSTDESK_LEGACY_CONFIG_DIR}"; do
    cat > "${_cfg_dir}/RustDesk2.toml" << EOFTOML
rendezvous_server = 'rs-ny.rustdesk.com:21116'
nat_type = 1
serial = 0

[options]
allow-auto-disconnect = 'N'
stop-service = 'N'
direct-server = 'Y'
disable-udp = 'N'
allow-linux-headless = 'Y'
EOFTOML

    cat > "${_cfg_dir}/RustDesk.toml" << EOFTOML
password = '${RUSTDESK_PASSWORD}'
EOFTOML
done

echo "   ✅ Pre-configured password and anti-disconnect options in config files"
echo "   📁 Config location: ${RUSTDESK_CONFIG_DIR}"

# Grant necessary permissions via TCC database (may require SIP disabled)
echo "🔐 Attempting to grant permissions..."

for _bid in com.carriez.RustDesk com.rustdesk.RustDesk; do
    sudo sqlite3 /Library/Application\ Support/com.apple.TCC/TCC.db \
        "INSERT OR REPLACE INTO access VALUES('kTCCServiceAccessibility','${_bid}',0,2,4,1,NULL,NULL,0,'UNUSED',NULL,0,$(date +%s));" 2>/dev/null || true
    sudo sqlite3 /Library/Application\ Support/com.apple.TCC/TCC.db \
        "INSERT OR REPLACE INTO access VALUES('kTCCServiceScreenCapture','${_bid}',0,2,4,1,NULL,NULL,0,'UNUSED',NULL,0,$(date +%s));" 2>/dev/null || true
done

# Resolve exact RustDesk binary path inside app bundle
RUSTDESK_CLI="/Applications/RustDesk.app/Contents/MacOS/RustDesk"
if [ ! -x "${RUSTDESK_CLI}" ]; then
    RUSTDESK_CLI="/Applications/RustDesk.app/Contents/MacOS/rustdesk"
fi

# Start RustDesk directly via binary FIRST (inherits runner TCC / ScreenCapture context; do NOT use `open -a` / LaunchServices)
echo "🚀 Starting RustDesk..."

xattr -dr com.apple.quarantine /Applications/RustDesk.app 2>/dev/null || true
nohup "${RUSTDESK_CLI}" >/tmp/rustdesk.log 2>&1 &
RUSTDESK_PID=$!

echo "   Waiting for RustDesk to initialize (PID: $RUSTDESK_PID)..."
sleep 10

if pgrep -if "RustDesk.app/Contents/MacOS/rustdesk" > /dev/null; then
    echo "   ✅ RustDesk is running"
else
    echo "   ⚠️ RustDesk not detected, retrying direct binary launch..."
    nohup "${RUSTDESK_CLI}" >/tmp/rustdesk.log 2>&1 &
    sleep 5
fi

echo "🔑 Setting up password..."

if [ -x "${RUSTDESK_CLI}" ]; then
    RUSTDESK_ID=""
    for _id_try in $(seq 1 12); do
        RUSTDESK_ID=$("${RUSTDESK_CLI}" --get-id 2>/dev/null || echo "")
        [ -n "${RUSTDESK_ID}" ] && break
        sleep 1
    done
    
    if [ -n "${RUSTDESK_ID}" ]; then
        echo "RUSTDESK_ID=${RUSTDESK_ID}" >> $GITHUB_ENV
        echo "   ✅ RustDesk ID: ${RUSTDESK_ID}"
    fi
    
    echo "   Attempting to set password (as current user first, avoiding root config ownership)..."
    PASSWORD_OUTPUT=$("${RUSTDESK_CLI}" --password "${RUSTDESK_PASSWORD}" 2>&1 || true)
    if echo "${PASSWORD_OUTPUT}" | grep -qi "error\|fail\|denied\|not found\|permission"; then
        echo "   ⚠️ User-level password set reported warning, retrying with sudo..."
        PASSWORD_OUTPUT=$(sudo "${RUSTDESK_CLI}" --password "${RUSTDESK_PASSWORD}" 2>&1 || true)
    fi
    
    if echo "${PASSWORD_OUTPUT}" | grep -qi "error\|fail\|denied\|not found"; then
        echo "   ⚠️ Password setting via CLI may have failed"
        PASSWORD_SET=false
    else
        echo "   ✅ Password command executed"
        PASSWORD_SET=true
    fi

    sudo chown -R "$(id -un)":staff "${RUSTDESK_CONFIG_DIR}" "${RUSTDESK_LEGACY_CONFIG_DIR}" 2>/dev/null || true
    echo "   Waiting for RustDesk relay registration (rs-ny.rustdesk.com:21116)..."
    sleep 8
    echo ""
    echo "   📂 Checking config directory structure..."
    ls -la "${RUSTDESK_CONFIG_DIR}/" 2>/dev/null || echo "   Config dir not accessible"
fi

echo "🔍 Checking RustDesk status..."

if pgrep -if "RustDesk.app/Contents/MacOS/rustdesk" > /dev/null; then
    echo ""
    echo "✅ RustDesk process is running!"
    echo ""
    
    if [ -z "${RUSTDESK_ID}" ]; then
        RUSTDESK_ID=$(cat "${RUSTDESK_CONFIG_DIR}/id" 2>/dev/null || \
                      grep -o '"id":"[^"]*"' "${RUSTDESK_CONFIG_DIR}"/*.json 2>/dev/null | head -1 | cut -d'"' -f4 || \
                      echo "")
    fi
    
    echo "╔══════════════════════════════════════════════════════════════════╗"
    echo "║                  🦀 RUSTDESK SETUP COMPLETE                      ║"
    echo "╚══════════════════════════════════════════════════════════════════╝"
    echo ""
    if [ -n "${RUSTDESK_ID}" ]; then
        echo "   🆔 RustDesk ID: ${RUSTDESK_ID}"
    else
        echo "   🆔 RustDesk ID: (check the RustDesk window or logs)"
    fi
    echo "   🔐 Password: (saved in private artifact)"
    echo ""
    echo "📊 RustDesk Process Info:"
    ps aux | grep -i rustdesk | grep -v grep || true
    
    echo ""
    echo "🌐 Network Status:"
    lsof -nP -i -a -c RustDesk 2>/dev/null || netstat -an | grep -E ":(21115|21116|21117|21118)" || echo "   RustDesk ports not yet listening (normal during startup)"
else
    echo ""
    echo "⚠️ RustDesk process not found. Retrying direct binary launch..."
    nohup "${RUSTDESK_CLI}" >/tmp/rustdesk.log 2>&1 &
    sleep 6
    
    if pgrep -if "RustDesk.app/Contents/MacOS/rustdesk" > /dev/null; then
        echo "✅ RustDesk is now running!"
    else
        echo "❌ Could not start RustDesk."
    fi
fi

echo ""
echo "🎉 RustDesk setup complete!"
