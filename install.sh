#!/bin/sh
# Builds /Applications/UsageBar.app, signs it with a stable local identity, and registers a login item.
set -eu
DIR="$(cd "$(dirname "$0")" && pwd)"
LABEL="com.usagebar.app"
APP="/Applications/UsageBar.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
IDENTITY="UsageBar Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

# A self-signed code-signing certificate, made once. Every build is signed with it, so the app keeps
# one identity and macOS does not ask for keychain or privacy permissions again after a rebuild.
# Trusting the certificate is the one step that asks for the login password.
ensure_signing_identity() {
  if security find-identity -v -p codesigning | grep -q "\"$IDENTITY\""; then
    return
  fi
  if ! security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
    cat > "$WORK/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/cert.cnf" \
      -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
      -name "$IDENTITY" -passout pass:usagebar -out "$WORK/id.p12"
    security import "$WORK/id.p12" -k "$KEYCHAIN" -P usagebar -T /usr/bin/codesign >/dev/null
  fi
  security find-certificate -c "$IDENTITY" -p "$KEYCHAIN" > "$WORK/trust.pem"
  echo "Trusting the \"$IDENTITY\" certificate for code signing (login password)..."
  security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/trust.pem"
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ensure_signing_identity

BUNDLE="$WORK/UsageBar.app"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
swiftc -O -o "$BUNDLE/Contents/MacOS/UsageBar" "$DIR/UsageBar.swift"
cp "$DIR/usage.py" "$BUNDLE/Contents/Resources/usage.py"
cp -R "$DIR/icons" "$BUNDLE/Contents/Resources/icons"
cat > "$BUNDLE/Contents/Info.plist" <<INFO
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>UsageBar</string>
  <key>CFBundleExecutable</key><string>UsageBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
INFO
codesign --force --deep --sign "$IDENTITY" "$BUNDLE"
codesign --verify --deep --strict --verbose=2 "$BUNDLE"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
pkill -x UsageBar 2>/dev/null || true
rm -rf "$APP"
cp -R "$BUNDLE" "$APP"

# Login item: opens the app once at login and exits. No KeepAlive, so Quit keeps the app closed.
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/usr/bin/open</string><string>$APP</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST
launchctl bootstrap "gui/$(id -u)" "$PLIST"

# ~/.local/bin is not on the default macOS PATH. /usr/local/bin is (/etc/paths).
# That directory is root-owned, so the link there asks for an admin password.
mkdir -p "$HOME/.local/bin"
ln -sfn "$DIR/usage.py" "$HOME/.local/bin/usagebar"

CLI_LINK="/usr/local/bin/usagebar"
current="$(readlink "$CLI_LINK" 2>/dev/null || true)"
if [ -e "$CLI_LINK" ] || [ -L "$CLI_LINK" ]; then
  case "$current" in
    */usage.py) ;;
    *)
      echo "usagebar: $CLI_LINK exists and is not this script; not replacing it." >&2
      exit 1
      ;;
  esac
fi
if [ "$current" = "$DIR/usage.py" ]; then
  :  # Already linked; skip the admin password.
elif [ -w /usr/local/bin ]; then
  ln -sfn "$DIR/usage.py" "$CLI_LINK"
else
  echo "Linking usagebar into /usr/local/bin (admin password)..."
  if [ ! -d /usr/local/bin ]; then
    sudo mkdir -p /usr/local/bin
  fi
  sudo ln -sfn "$DIR/usage.py" "$CLI_LINK"
fi
echo "UsageBar installed: $APP (starts at login via $PLIST)"
echo "CLI: $CLI_LINK"
