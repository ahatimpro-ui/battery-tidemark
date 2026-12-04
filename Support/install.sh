#!/bin/sh
# Battery Tidemark helper installer. Run as root (the app runs it through an administrator password prompt).
set -eu
LABEL=local.plateau.helper
BIN=/Library/PrivilegedHelperTools/$LABEL
PLIST=/Library/LaunchDaemons/$LABEL.plist
DIR="/Library/Application Support/Plateau"

[ "$(id -u)" = 0 ] || { echo "must run as root" >&2; exit 1; }

case "${1:-}" in
install)
  OWNER_UID="$2"; SRC="$3"
  case "$OWNER_UID" in ''|*[!0-9]*) echo "bad uid" >&2; exit 1;; esac
  launchctl bootout system/$LABEL 2>/dev/null || true
  mkdir -p /Library/PrivilegedHelperTools "$DIR"
  chown root:wheel "$DIR"; chmod 755 "$DIR"
  install -m 755 -o root -g wheel "$SRC/tidemark-helper" "$BIN"
  install -m 644 -o root -g wheel "$SRC/$LABEL.plist" "$PLIST"
  # The settings file belongs to the user so the app can write it without a password.
  [ -f "$DIR/config.json" ] && [ ! -L "$DIR/config.json" ] || { rm -f "$DIR/config.json"; echo '{}' > "$DIR/config.json"; }
  chown "$OWNER_UID" "$DIR/config.json"; chmod 644 "$DIR/config.json"
  launchctl bootstrap system "$PLIST"
  echo "installed"
  ;;
uninstall)
  launchctl bootout system/$LABEL 2>/dev/null || true
  [ -x "$BIN" ] && "$BIN" --restore || true
  rm -f "$BIN" "$PLIST"
  rm -rf "$DIR"
  echo "uninstalled"
  ;;
*) echo "usage: install.sh install <uid> <resources-dir> | uninstall" >&2; exit 2;;
esac
