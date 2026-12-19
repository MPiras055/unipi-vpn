#!/usr/bin/env bash
# unipi-vpn setup: installs dependencies + the SonicWall Connect Tunnel client (if missing),
# creates the VPN profile, stores your credentials, installs the user service.
# Run as your normal user (sudo is requested only for packages and the vendor client installer).
set -euo pipefail

CT_URL="https://software.sonicwall.com/CT-NX-VPNClients/CT-12.4.3/ConnectTunnel_Linux64-12.43.00281.tar"
CT_SHA256="42b240d6700551e58098b51eca2fd8408f6c623c7a28a5ad1d8c51d97a8e6c38"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="${UNIPI_VPN_BINDIR:-$HOME/.local/bin}"
CFG="$HOME/.config/unipi-vpn"
YES=0 DRY=0 SYSTEMD=1 SKIP_CLIENT=0 ENABLE=0 CLIENT_TAR=""
SERVER="access.unipi.it" REALM="Internet attraverso UNIPI" PROFILE="Unipi Connect"
USERNAME="" PROBE="" ESP=""

usage() { cat <<U
Usage: ./setup.sh [options]
  --yes              no questions (needs --username; password is then set later with 'unipi-vpn password')
  --dry-run          print what would be done, change nothing
  --no-systemd       do not install the user service (use 'unipi-vpn run' in a terminal)
  --enable           start the VPN service automatically at login
  --skip-client      do not install the SonicWall client (it must already provide 'startct')
  --client-tar FILE  use an already downloaded ConnectTunnel_Linux64-*.tar (offline install)
  --server HOST      gateway (default $SERVER)
  --realm  GROUP     login group (default "$REALM")
  --profile NAME     profile name (default "$PROFILE")
  --username USER    SonicWall username
  --probe HOST:PORT  a host reachable only through the VPN, used as health check (optional)
  --esp-off          skip the ESP/UDP-4500 probe (faster connects if UDP 4500 is blocked)
U
}
while [ $# -gt 0 ]; do
  case "$1" in
    --yes|-y) YES=1;; --dry-run) DRY=1;; --no-systemd) SYSTEMD=0;; --enable) ENABLE=1;;
    --skip-client) SKIP_CLIENT=1;; --client-tar) CLIENT_TAR="${2:?}"; shift;;
    --server) SERVER="${2:?}"; shift;; --realm) REALM="${2:?}"; shift;;
    --profile) PROFILE="${2:?}"; shift;; --username) USERNAME="${2:?}"; shift;;
    --probe) PROBE="${2:?}"; shift;; --esp-off) ESP=off;;
    -h|--help) usage; exit 0;; *) echo "unknown option: $1"; usage; exit 64;;
  esac; shift
done

say()  { printf '\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ $DRY = 1 ]; then echo "  [dry-run] $*"; else "$@"; fi; }
ask()  { # ask "question" default -> sets REPLY
  if [ $YES = 1 ]; then REPLY="$2"; return; fi
  read -r -p "$1 [$2] " REPLY || REPLY=""; REPLY="${REPLY:-$2}"; }
confirm() { [ $YES = 1 ] && return 0; local r; read -r -p "$1 [Y/n] " r || r=""; [[ ! "$r" =~ ^[Nn] ]]; }

[ "$(id -u)" != 0 ] || die "run as your normal user, not root (sudo is asked for when needed)"
[ "$(uname -s)" = Linux ] || die "Linux only"
[ -r "$HERE/unipi-vpn" ] || die "run setup.sh from the unpacked bundle (unipi-vpn script not found next to it)"
ARCH="$(uname -m)"

SUDO=""; [ "$(id -u)" = 0 ] || SUDO="sudo"
. /etc/os-release 2>/dev/null || true
FAMILY="${ID:-}  ${ID_LIKE:-}"
case " $FAMILY " in
  *debian*|*ubuntu*) PM=apt;  PKGS_PY="python3"; PKGS_SECRET="libsecret-tools"; PKGS_JAVA="default-jre-headless"; PKGS_BZ="bzip2"; PKGS_NOTIFY="libnotify-bin"; PKGS_GLIB="libglib2.0-bin";;
  *fedora*|*rhel*|*centos*) PM=dnf; PKGS_PY="python3"; PKGS_SECRET="libsecret"; PKGS_JAVA="java-17-openjdk-headless"; PKGS_BZ="bzip2"; PKGS_NOTIFY="libnotify"; PKGS_GLIB="glib2";;
  *arch*|*manjaro*) PM=pacman; PKGS_PY="python"; PKGS_SECRET="libsecret"; PKGS_JAVA="jre-openjdk-headless"; PKGS_BZ="bzip2"; PKGS_NOTIFY="libnotify"; PKGS_GLIB="glib2";;
  *suse*) PM=zypper; PKGS_PY="python3"; PKGS_SECRET="libsecret-tools"; PKGS_JAVA="java-17-openjdk-headless"; PKGS_BZ="bzip2"; PKGS_NOTIFY="libnotify-tools"; PKGS_GLIB="glib2-tools";;
  *) PM="";;
esac

pkg_install() {  # pkg_install pkg...
  [ $# -gt 0 ] || return 0
  case "$PM" in
    apt)    run $SUDO apt-get install -y "$@";;
    dnf)    run $SUDO dnf install -y "$@";;
    pacman) run $SUDO pacman -S --needed --noconfirm "$@";;
    zypper) run $SUDO zypper --non-interactive install "$@";;
    *) warn "unknown distribution: please install manually: $*"; return 1;;
  esac
}

java_major() { java -version 2>&1 | sed -n '1s/.*"\([0-9]*\)\.\?\([0-9]*\).*/\1 \2/p' | { read -r a b; [ "$a" = 1 ] && echo "$b" || echo "$a"; }; }

# ---------------------------------------------------------------- dependencies
say "Checking dependencies"
need=()
command -v python3 >/dev/null || need+=($PKGS_PY)
command -v secret-tool >/dev/null || need+=($PKGS_SECRET)
command -v notify-send >/dev/null || need+=($PKGS_NOTIFY)
if ! command -v java >/dev/null || [ "$(java_major 2>/dev/null || echo 0)" -lt 11 ] 2>/dev/null; then need+=($PKGS_JAVA); fi
if [ $SKIP_CLIENT = 0 ] && [ ! -x /usr/local/Aventail/startct.sh ] && ! command -v startct >/dev/null; then
  command -v bzip2 >/dev/null || need+=($PKGS_BZ)
fi
if [ ${#need[@]} -gt 0 ]; then
  echo "Missing packages: ${need[*]}"
  if [ -z "$PM" ]; then warn "unknown package manager; install them yourself and re-run"
  elif confirm "Install them with $PM (uses sudo)?"; then pkg_install "${need[@]}" || warn "some packages failed to install"; fi
else echo "all present"; fi
[ $DRY = 1 ] || command -v python3 >/dev/null || die "python3 is required"
command -v secret-tool >/dev/null || warn "no secret-tool: the password will be kept in a mode-600 file instead of the keyring"

# ---------------------------------------------------------------- client
CLIENT_MARK="$CFG/client-installed-by-setup"
client_present() { [ -x /usr/local/Aventail/startct.sh ] || command -v startct >/dev/null; }
if [ $SKIP_CLIENT = 1 ]; then
  say "Skipping client install (--skip-client)"
elif client_present; then
  say "SonicWall Connect Tunnel already installed"
else
  say "Installing the SonicWall Connect Tunnel client"
  [ "$ARCH" = x86_64 ] || die "the SonicWall 12.4.3 Linux client is x86_64 only (this is $ARCH). Install a client yourself, then re-run with --skip-client"
  WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
  if [ -n "$CLIENT_TAR" ]; then cp "$CLIENT_TAR" "$WORK/ct.tar"
  else
    echo "Downloading from SonicWall ($CT_URL)"
    if [ $DRY = 1 ]; then echo "  [dry-run] curl/wget $CT_URL"; else
      if command -v curl >/dev/null; then curl -fL --proto '=https' -o "$WORK/ct.tar" "$CT_URL"
      elif command -v wget >/dev/null; then wget -O "$WORK/ct.tar" "$CT_URL"
      else die "need curl or wget (or pass --client-tar FILE)"; fi
    fi
  fi
  if [ $DRY = 0 ]; then
    got="$(sha256sum "$WORK/ct.tar" | cut -d' ' -f1)"
    [ "$got" = "$CT_SHA256" ] || die "checksum mismatch for the client archive (got $got). Refusing to install."
    mkdir "$WORK/x"; tar -xf "$WORK/ct.tar" -C "$WORK/x"
    [ -f "$WORK/x/install.sh" ] || die "unexpected archive layout"
    echo "The vendor installer needs root (it installs into /usr/local/Aventail and loads the tun module)."
    confirm "Run it with sudo now?" || die "client not installed"
    ( cd "$WORK/x" && $SUDO bash ./install.sh --auto ) || die "vendor installer failed"
    mkdir -p "$CFG"; : > "$CLIENT_MARK"
  else echo "  [dry-run] verify sha256, run vendor install.sh --auto via sudo"; fi
  if [ $DRY = 0 ] && [ -x /usr/local/Aventail/AvConnect ] && command -v ldd >/dev/null; then
    miss="$(ldd /usr/local/Aventail/AvConnect 2>&1 | grep 'not found' || true)"
    [ -z "$miss" ] || warn "the client is missing shared libraries:\n$miss"
  fi
fi
export PATH="/usr/local/Aventail:$PATH"
export UNIPI_VPN_STARTCT="${UNIPI_VPN_STARTCT:-$(command -v startct || echo startct)}"

# ---------------------------------------------------------------- install the script
say "Installing unipi-vpn into $BIN"
run mkdir -p "$BIN" "$CFG"
run install -m 755 "$HERE/unipi-vpn" "$BIN/unipi-vpn"
case ":$PATH:" in *":$BIN:"*) ;; *) warn "$BIN is not in your PATH; add:  export PATH=\"$BIN:\$PATH\"";; esac

# ---------------------------------------------------------------- configuration
say "Configuration"
[ -n "$USERNAME" ] || { [ $YES = 1 ] && die "--yes needs --username"; ask "SonicWall username (e.g. your university account)" ""; USERNAME="$REPLY"; }
[ -n "$USERNAME" ] || die "a username is required"
if [ $YES = 0 ]; then
  ask "Gateway server" "$SERVER"; SERVER="$REPLY"
  ask "Login group (realm)" "$REALM"; REALM="$REPLY"
  ask "Profile name" "$PROFILE"; PROFILE="$REPLY"
  if [ -z "$PROBE" ]; then ask "Health-check host:port reachable only via the VPN (empty = just check the tun interface)" ""; PROBE="$REPLY"; fi
  if [ -z "$ESP" ]; then confirm "Skip the ESP/UDP-4500 probe? (saves ~2 s per connect when UDP 4500 is blocked; harmless otherwise)" && ESP=off; fi
fi
if [ $DRY = 0 ]; then
  UV="$BIN/unipi-vpn"
  # set_conf via python: avoids quoting problems with arbitrary user input
  python3 -I - "$CFG/config" "$USERNAME" "$PROFILE" "$PROBE" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); p.parent.mkdir(parents=True, exist_ok=True)
vals = dict(zip(("username", "profile", "probe"), sys.argv[2:5]))
old = {}
if p.exists():
    for l in p.read_text().splitlines():
        k, _, v = l.partition("=")
        if k.strip(): old[k.strip()] = v.strip()
old.update({k: v for k, v in vals.items() if v})
p.write_text("".join(f"{k}={v}\n" for k, v in old.items()))
PY
  chmod 600 "$CFG/config"
else echo "  [dry-run] write $CFG/config (username=$USERNAME profile=$PROFILE probe=${PROBE:-<none>})"; fi

# ---------------------------------------------------------------- profile
say "Creating the Connect Tunnel profile '$PROFILE'"
if [ $DRY = 1 ]; then echo "  [dry-run] startct --addprofile --name '$PROFILE' --server $SERVER --realm '$REALM' --username $USERNAME"
elif ! command -v "$UNIPI_VPN_STARTCT" >/dev/null && [ ! -x "$UNIPI_VPN_STARTCT" ]; then warn "no startct available: profile not created"
else
  "$BIN/unipi-vpn" down --stop >/dev/null 2>&1 || true   # the client allows a single instance
  if "$BIN/unipi-vpn" profile list 2>/dev/null | grep -qF "$PROFILE"; then echo "profile already exists, keeping it"
  else
    JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -Djava.awt.headless=true" \
      "$BIN/unipi-vpn" profile add --server "$SERVER" --realm "$REALM" --username "$USERNAME" \
      && touch "$CFG/profile-created-by-setup" || warn "could not create the profile; run: unipi-vpn profile add ..."
  fi
fi
[ "$ESP" = off ] && run "$BIN/unipi-vpn" esp off || true

# ---------------------------------------------------------------- password
say "Password"
if [ $YES = 1 ]; then echo "skipped (--yes): run 'unipi-vpn password' to store it in the keyring"
elif [ $DRY = 1 ]; then echo "  [dry-run] unipi-vpn password"
else "$BIN/unipi-vpn" password || warn "password not stored; run 'unipi-vpn password' later"; fi

# ---------------------------------------------------------------- service
if [ $SYSTEMD = 1 ] && command -v systemctl >/dev/null; then
  say "Installing the systemd user service"
  run "$BIN/unipi-vpn" install
  [ $ENABLE = 1 ] && run "$BIN/unipi-vpn" enable
else
  say "No systemd service (use 'unipi-vpn run' in a terminal or tmux)"
fi

say "Done"
cat <<D
  unipi-vpn up        connect          unipi-vpn down     disconnect
  unipi-vpn status    show state       unipi-vpn doctor   check the installation
  unipi-vpn password  change password  ./uninstall.sh      remove everything
D
