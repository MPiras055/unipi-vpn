# unipi-vpn

A small background service that keeps the **SonicWall Connect Tunnel** VPN (University of Pisa) connected,
without the GUI, and lets you toggle it with one command (`unipi-vpn up` / `down`).
It logs in with the password from your desktop keyring, checks that traffic really flows through the tunnel,
reconnects after outages/suspend, and keeps a client parked so reconnecting takes ~3 s.

## Install

```sh
git clone <this repository> unipi-vpn && cd unipi-vpn
./setup.sh
```

(or unpack a release tarball: `tar xf unipi-vpn-1.0.0.tar.gz && cd unipi-vpn-1.0.0`).

`setup.sh` (run it as your normal user, not root):

1. installs missing dependencies (python3, a JRE ≥ 11, libsecret `secret-tool`, libnotify) with apt / dnf / pacman / zypper, asking first;
2. installs the Connect Tunnel client if missing: it is **downloaded from SonicWall** (not redistributed here), checked against a pinned SHA-256, then installed with the vendor installer (sudo). Offline: `--client-tar ConnectTunnel_Linux64-12.43.00281.tar`. Client is x86_64 only;
3. asks for your SonicWall username (and server / login group, defaults are Unipi's), creates the profile;
4. asks for your password and stores it in the keyring (never in a file/command line; if there is no keyring it falls back to a mode-600 file);
5. installs `~/.local/bin/unipi-vpn` and a `systemd --user` service (not started at login unless `--enable`).

Useful options: `--yes --username U` (non-interactive), `--dry-run`, `--no-systemd`, `--enable`, `--skip-client`, `--probe host:port`, `--esp-off`. See `./setup.sh --help`.

You need "Accesso alla rete privata di Ateneo" enabled on your account (autenticazione.unipi.it). Accounts that require a second factor (TOTP) are not supported by the automatic login.

## Use

```
unipi-vpn up | down | toggle | status      connect, disconnect, query (exit 0 = up)
unipi-vpn password                         change the stored password (hidden prompt)
unipi-vpn doctor                           check dependencies, credentials, profile, gateway
unipi-vpn enable | disable                 autostart at login on/off
unipi-vpn logs | verbose on|off            service log / per-phase timings
unipi-vpn esp on|off                       skip the ESP/UDP-4500 probe (faster connects if UDP 4500 is blocked)
unipi-vpn run                              foreground, no systemd (Ctrl-C disconnects)
```

Config: `~/.config/unipi-vpn/config` (`key=value`: `username`, `profile`, `probe=host:port` — a host reachable only via the VPN, otherwise a `tun` interface is the health check — `gateway`, `verbose`, `repark`, `login_timeout`).

No systemd? Use `unipi-vpn run` in a terminal/tmux. No keyring daemon (servers)? The password goes to `~/.config/unipi-vpn/password` (mode 600). Works without a display (the client is run headless).

## Troubleshooting

* **Dropped connection:** the service probes the tunnel every 30 s and reconnects on its own (backoff 5/10/30/60 s). Watch it with `unipi-vpn logs`. Set `probe=host:port` for a reliable check; the default only looks for a `tun` interface. Timings: `UNIPI_VPN_HEARTBEAT`, `UNIPI_VPN_RECHECK` (seconds).
* **Anything odd:** `unipi-vpn doctor`; `unipi-vpn verbose on` adds per-phase timings to the log.
* **After upgrading:** the systemd unit is refreshed on the next `unipi-vpn` control command, or run `unipi-vpn install` then `unipi-vpn restart`.

## Uninstall

```sh
./uninstall.sh              # service, config, stored password, profile created by setup; asks about the client
./uninstall.sh --all        # also removes the client + ~/.sonicwall if setup.sh installed it
./uninstall.sh --keep-client --yes
```
Installed packages (java, libsecret-tools) are left alone.

## Notes

* Only one Connect Tunnel instance can run at a time: stop the service before using the vendor GUI/`startct` by hand.
* The client's own "connected" is never trusted; a TCP probe through the tunnel decides.
* The SonicWall client is proprietary and is never included in this repository; `setup.sh` fetches it from SonicWall's own download server.
* Maintainers: bump `VERSION` and `VERSION` in `unipi-vpn` together, add a `CHANGELOG.md` entry, then `./release.sh [--tag]` (needs a clean tree; runs the tests, builds the tarball and its `.sha256`). Tests: `python3 -m unittest discover -s tests`.
* Licence: MIT (this repository only, not the SonicWall client).
* Not affiliated with SonicWall or the University of Pisa.
