# Changelog

## 1.1.0
- Auto-recovery: the tunnel is probed every 30 s (was 300 s) and re-probed after 10 s on a failure, so a dead
  tunnel is reconnected within about a minute. `UNIPI_VPN_HEARTBEAT` / `UNIPI_VPN_RECHECK` override the timings.
- The systemd unit is rewritten automatically when it is stale after an upgrade; it now waits for
  `network-online.target` and never hits the start-rate limit.
- Client logs older than 14 days are pruned when the service starts.
- Config writes are atomic; the daemon works without `gdbus`.
- `doctor` also checks the probe target format and that the unit is up to date.
- Test suite (fake client, tunnel-loss recovery) and CI.
- `release.sh` runs the checks, writes a SHA-256 file and can tag.

## 1.0.0
- Headless SonicWall Connect Tunnel service with setup/uninstall.
