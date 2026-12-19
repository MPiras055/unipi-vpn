#!/usr/bin/env bash
# Removes everything setup.sh installed. Asks before touching the SonicWall client.
set -uo pipefail
YES=0 ALL=0 KEEP_CLIENT=0 DRY=0
BIN="${UNIPI_VPN_BINDIR:-$HOME/.local/bin}"
CFG="$HOME/.config/unipi-vpn"
for a in "$@"; do case "$a" in
  --yes|-y) YES=1;; --all) ALL=1; YES=1;; --keep-client) KEEP_CLIENT=1;; --dry-run) DRY=1;;
  -h|--help) echo "Usage: ./uninstall.sh [--yes] [--all] [--keep-client] [--dry-run]
  --yes          no questions; remove only what setup.sh created (client kept unless --all)
  --all          also remove the SonicWall client and ~/.sonicwall (only if setup.sh installed it, else needs confirmation)
  --keep-client  never touch the SonicWall client
  --dry-run      show what would be done"; exit 0;;
  *) echo "unknown option $a"; exit 64;; esac; done
say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
run() { if [ $DRY = 1 ]; then echo "  [dry-run] $*"; else "$@"; fi; }
confirm() { [ $YES = 1 ] && return 0; local r; read -r -p "$1 [y/N] " r || r=""; [[ "$r" =~ ^[Yy] ]]; }
[ "$(id -u)" != 0 ] || { echo "run as your normal user"; exit 1; }

UV="$BIN/unipi-vpn"; [ -x "$UV" ] || UV="$(command -v unipi-vpn || true)"
PROFILE="$(sed -n 's/^profile=//p' "$CFG/config" 2>/dev/null | head -1)"; PROFILE="${PROFILE:-Unipi Connect}"
BY_SETUP=0; [ -e "$CFG/client-installed-by-setup" ] && BY_SETUP=1
PROF_BY_SETUP=0; [ -e "$CFG/profile-created-by-setup" ] && PROF_BY_SETUP=1

say "Stopping and removing the service"
if command -v systemctl >/dev/null; then
  [ -n "$UV" ] && run "$UV" down --stop >/dev/null 2>&1
  run systemctl --user disable --now unipi-vpn.service 2>/dev/null
  run rm -f "$HOME/.config/systemd/user/unipi-vpn.service"
  run systemctl --user daemon-reload 2>/dev/null
fi
[ $DRY = 1 ] || pkill -u "$(id -u)" -f "[u]nipi-vpn daemon" 2>/dev/null || true

if [ $PROF_BY_SETUP = 1 ] && [ -n "$UV" ] && [ $DRY = 0 ]; then
  say "Deleting the Connect Tunnel profile '$PROFILE' created by setup"
  "$UV" profile delete --name "$PROFILE" >/dev/null 2>&1 || echo "  (could not delete it; fine if the client is gone)"
fi

say "Removing the stored password"
if [ -n "$UV" ] && [ $DRY = 0 ]; then "$UV" forget; elif command -v secret-tool >/dev/null; then run secret-tool clear service unipi-vpn; fi

say "Removing files"
run rm -f "$BIN/unipi-vpn"
run rm -rf "$CFG" "${XDG_RUNTIME_DIR:-/tmp}/unipi-vpn"

if [ $KEEP_CLIENT = 0 ] && [ -x /usr/local/Aventail/uninstall.sh ]; then
  if { [ $BY_SETUP = 1 ] && [ $ALL = 1 ]; } || { [ $ALL = 0 ] && [ $YES = 0 ] && confirm "Also uninstall the SonicWall Connect Tunnel client (sudo; other apps may use it$([ $BY_SETUP = 1 ] && echo ' - it was installed by setup'))?"; }; then
    say "Uninstalling the SonicWall client"
    run sudo /usr/local/Aventail/uninstall.sh
    if [ $ALL = 1 ] || confirm "Delete ~/.sonicwall (client profiles and logs)?"; then run rm -rf "$HOME/.sonicwall"; fi
  else echo "SonicWall client left in place."; fi
fi
say "Done. (Installed packages such as java/libsecret-tools were not removed.)"
