# Executor for Proxmox VE

Install [UsefulSoftwareCo Executor](https://github.com/UsefulSoftwareCo/executor) in a Debian 13 LXC using Community Scripts. This installer runs one upstream Docker image with embedded PGlite. The defaults are an unprivileged container with nesting and keyctl, two vCPUs, 4 GiB RAM and 24 GiB disk. The published self-host image supports amd64 and arm64.

This installs the **Executor 2 self-host beta** documented upstream. It tracks the exact version and GHCR digest in [release.txt](release.txt).

## Install on Proxmox

Run as root in the Proxmox VE host shell.

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/NumberedThought/executor-proxmox-scripts/main/ct/executor.sh)"
```

Keep the default Debian version, unprivileged mode, nesting and keyctl. If you plan to tunnel through SSH and the LXC has no SSH access yet, choose Advanced Settings and enable SSH with your public key, leaving the root password unset. The [verification report](VERIFICATION.md) lists the tested environments.

## First-owner setup

Executor initially listens only on the LXC's `127.0.0.1:4400`. The first person to complete setup becomes the owner. From your workstation, tunnel to an SSH account on the LXC. Replace `root@LXC_IP` with that account and address.

```bash
ssh -o ExitOnForwardFailure=yes -N -L 127.0.0.1:4400:127.0.0.1:4400 root@LXC_IP
```

Keep the tunnel open and visit **http://localhost:4400**. Create the administrator and organization in **Set up Executor**. You can skip connecting assistants and accounts.

If your TLS reverse proxy can reach the LXC's loopback listener, keep that listener. On the LXC, set `BETTER_AUTH_URL` in `/opt/executor/app.env` to the exact HTTPS origin users open, including any non-default port. Preserve the request host, have the proxy append the connecting peer to `X-Forwarded-For`, and set `EXECUTOR_TRUSTED_PROXIES` to the actual proxy addresses only. Keep the route private until owner setup is complete. Run `executor-update --apply-config` as root, then verify sign-in at the HTTPS origin. [Upstream proxy and deployment guide](https://executor.sh/docs/run/self-host/deploy)

## NetBird Reverse Proxy

Complete [first-owner setup](#first-owner-setup) over the private SSH tunnel before changing the listener or enabling a NetBird route. Use a NetBird client inside the Executor LXC with its NetBird IPv4 assigned to a local interface. Run `netbird status` and `ip -4 addr show` inside the LXC to check the address.

If Executor was already installed, run this as root inside the LXC before editing `app.env`. Normal updates check the image release pin. This command installs the current updater itself without starting Executor or changing its data, environment, or release pin. Fresh installs already include it.

```bash
(
  set -e
  umask 077
  updater_tmp=$(mktemp /usr/local/sbin/.executor-update.XXXXXXXX)
  trap 'rm -f -- "$updater_tmp"' EXIT
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 --connect-timeout 15 --max-time 60 \
    -o "$updater_tmp" https://raw.githubusercontent.com/NumberedThought/executor-proxmox-scripts/main/install/executor-update.sh
  test -s "$updater_tmp"
  bash -n "$updater_tmp"
  chmod 0755 "$updater_tmp"
  flock /run/lock/executor-update.lock mv -T -- "$updater_tmp" /usr/local/sbin/executor-update
)
```

1. In the NetBird dashboard, open **Reverse Proxy → Add Service**. Select service mode **HTTP** and choose the HTTPS hostname users will open. Add a **Peer** target, select the Executor LXC's NetBird peer, and set target protocol **HTTP**, port **4400**, and path **/**. Enable **Pass Host Header** and **Preserve Full Path**. NetBird terminates TLS and forwards HTTP over the NetBird tunnel. [NetBird service setup](https://docs.netbird.io/manage/reverse-proxy#quick-start) · [HTTP forwarding settings](https://docs.netbird.io/manage/reverse-proxy/service-configuration)
2. Set **Use service authentication** on the target. For browser access, enable NetBird SSO restricted to the intended groups, or use **NetBird-Only Access** with approved peer groups when the cluster supports private services. NetBird access controls gate the route and users still sign in to Executor. Restrict direct access to TCP 4400 with NetBird policy or the LXC firewall so other peers cannot skip the proxy's gate. [NetBird authentication and access restrictions](https://docs.netbird.io/manage/reverse-proxy/authentication)
3. In `/opt/executor/app.env`, set the following values, replacing both examples. Use the exact public-facing HTTPS origin with no path. `EXECUTOR_BIND` accepts one local IPv4 address and defaults to `127.0.0.1` when omitted.

   ```dotenv
   EXECUTOR_BIND=100.90.12.34
   BETTER_AUTH_URL=https://executor.example.com
   ```

4. Run `executor-update --apply-config` as root. Check `curl --noproxy '*' -fsS http://100.90.12.34:4400/health` inside the LXC, then verify that an approved browser can sign in at the NetBird HTTPS origin and that an unauthorized browser is blocked.
5. NetBird sets `X-Forwarded-For` and `X-Real-IP` for HTTP targets. Leave `EXECUTOR_TRUSTED_PROXIES` unset unless you verify the immediate TCP source at the LXC and that the proxy supplies the correct connecting client IP in `X-Forwarded-For`. See the source with `ss -tn '( sport = :4400 )'` while making a proxied request. If verified, set only the observed proxy IPs and run `executor-update --apply-config` again. [NetBird source IP guidance](https://docs.netbird.io/manage/reverse-proxy/service-configuration) · [Executor trusted proxies](https://executor.sh/docs/run/self-host/deploy)

### Recover after a reboot

Docker can start before NetBird has assigned the address. If `/opt/executor/migration.pending` exists, follow the [backup recovery instructions](#back-up-and-restore) before restarting.

If Executor is down after a reboot, check `netbird status` and `ip -4 addr show` until the configured address is present. As root inside the LXC, run `docker restart executor` and repeat the local `/health` check above. If the peer's IPv4 changed, correct `EXECUTOR_BIND` in `app.env` and run `executor-update --apply-config`.

## Update inside the LXC

```bash
update
```

Run as root. This refreshes APT metadata and prints Debian's simulated upgrades. It also activates a newer digest-pinned Executor release when published in this repository, pulling the image if needed. It takes a stopped backup before replacing Executor. For an Executor-only check use `executor-update`. Use `executor-update --apply-config` after editing `/opt/executor/app.env`. Set Docker env-file entries as `KEY=value`.

```bash
curl -fsS http://127.0.0.1:4400/health
docker logs --tail 100 executor
```

Use the configured IPv4 in the health URL if you changed the listener. The updater checks that address on activation, update checks, and maintenance restarts. Docker's image healthcheck probes loopback, so the updater disables that check for a listener on another address. Check that listener's `/health` endpoint for service monitoring.

## Back up and restore

`/opt/executor/data` holds the entire upstream `/app/data` directory, including the product database, app data and files, and generated auth and encryption keys. Backups also include the active environment overrides and release pin. Bundled telemetry under `/app/motel-data` is ephemeral. The installer disables optional upstream product analytics by default. [Upstream storage guide](https://executor.sh/docs/run/self-host/storage-and-updates)

```bash
executor-update --backup
```

A backup briefly stops a running Executor and prints a directory under `/opt/executor/backups`. Keep backups private and copy them to encrypted storage outside the LXC. The archive contains credentials and key material. Allow disk space for the live data, backups and a staged restore.

If an activation fails, read `/opt/executor/migration.pending` and inspect `docker logs executor`. A newer release may already have changed the embedded database. Restore the complete pre-update backup before booting the older image. Keep proxy access restricted during recovery.

```bash
executor-update --restore /opt/executor/backups/BACKUP_DIRECTORY
```

Use the directory printed during backup or named in the marker. The restore stages a fresh data directory, preserves the replaced files under `backups/replaced.*`, and boots the backup's exact image and applied environment. Verify `/health` and sign in with the existing account. Keep the original encryption key with the data if you supplied one.

If the first activation fails and the marker says `Backup: none (initial install)`, inspect the logs and fix the startup error. For a clean retry before owner setup, stop and remove the `executor` Docker container if it exists. Move `data`, `migration.pending`, and any `release` or `app.applied.env` files out of `/opt/executor` to a private directory. Then run `executor-update` inside the LXC.
