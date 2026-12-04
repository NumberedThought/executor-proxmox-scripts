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

Executor listens only on the LXC's `127.0.0.1:4400`. The first person to complete setup becomes the owner. From your workstation, tunnel to an SSH account on the LXC. Replace `root@LXC_IP` with that account and address.

```bash
ssh -o ExitOnForwardFailure=yes -N -L 127.0.0.1:4400:127.0.0.1:4400 root@LXC_IP
```

Keep the tunnel open and visit **http://localhost:4400**. Create the administrator and organization in **Set up Executor**. You can skip connecting assistants and accounts.

For remote access, use a TLS reverse proxy that can reach the LXC's loopback listener. On the LXC, set `BETTER_AUTH_URL` in `/opt/executor/app.env` to the exact HTTPS origin users open, including any non-default port. Preserve the request host, have the proxy append the connecting peer to `X-Forwarded-For`, and set `EXECUTOR_TRUSTED_PROXIES` to the actual proxy addresses only. Keep the route private until owner setup is complete. Run `executor-update --apply-config` as root, then verify sign-in at the HTTPS origin. [Upstream proxy and deployment guide](https://executor.sh/docs/run/self-host/deploy)

## Update inside the LXC

```bash
update
```

Run as root. This refreshes APT metadata and prints Debian's simulated upgrades. It also activates a newer digest-pinned Executor release when published in this repository, pulling the image if needed. It takes a stopped backup before replacing Executor. For an Executor-only check use `executor-update`. Use `executor-update --apply-config` after editing `/opt/executor/app.env`. Set Docker env-file entries as `KEY=value`.

```bash
curl -fsS http://127.0.0.1:4400/health
docker logs --tail 100 executor
```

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
