#!/usr/bin/env bash
# Run the mediactl web interface at login via a per-user launchd agent (macOS).
# Usage: webui/install.sh [install|uninstall|status|print]
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(dirname "$DIR")"
LABEL=com.mediastack.webui
PLIST="${MEDIACTL_PLIST:-$HOME/Library/LaunchAgents/$LABEL.plist}"
PORT="${MEDIACTL_WEB_PORT:-7600}"
DOMAIN="gui/$(id -u)"

render() {
  local py; py=$(command -v python3) || { echo "python3 not found" >&2; exit 1; }
  sed -e "s|@PYTHON@|$py|g" -e "s|@REPO@|$REPO|g" -e "s|@HOME@|$HOME|g" -e "s|@PORT@|$PORT|g" \
    "$DIR/$LABEL.plist.template"
}

case "${1:-install}" in
  print) render ;;
  install)
    mkdir -p "$(dirname "$PLIST")" "$HOME/Library/Logs"
    render > "$PLIST"
    plutil -lint "$PLIST" >/dev/null
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    launchctl bootstrap "$DOMAIN" "$PLIST"
    echo "Installed. Web interface: http://127.0.0.1:$PORT (log: ~/Library/Logs/mediactl-web.log)"
    echo "If the drives are not readable from it, grant python3 access to Removable Volumes in System Settings > Privacy & Security."
    ;;
  uninstall)
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
    echo "Removed $LABEL."
    ;;
  status) launchctl print "$DOMAIN/$LABEL" 2>&1 | head -20 ;;
  *) echo "usage: webui/install.sh [install|uninstall|status|print]" >&2; exit 2 ;;
esac
