#!/usr/bin/env bash
# Copyright (c) 2021-2026 community-scripts ORG
# Author: NumberedThought
# License: MIT | https://github.com/community-scripts/core/raw/main/LICENSE
# Source: https://github.com/UsefulSoftwareCo/executor

# shellcheck disable=SC1091
source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check

if [[ "$( . /etc/os-release && printf '%s:%s' "$ID" "$VERSION_ID" )" != debian:13 ]]; then
  msg_error "Executor requires Debian 13."
  exit 1
fi
case "$(dpkg --print-architecture)" in
  amd64 | arm64) ;;
  *) msg_error "Executor requires amd64 or arm64."; exit 1 ;;
esac

update_os
msg_info "Installing Docker"
$STD apt-get install -y --no-install-recommends ca-certificates curl docker.io docker-cli
systemctl enable --now docker.service
docker info >/dev/null
msg_ok "Installed Docker"

previous_umask=$(umask)
umask 077
install -d -m 0700 /opt/executor /opt/executor/backups
if [[ ! -e /opt/executor/app.env ]]; then
  cat >/opt/executor/app.env.new <<'ENV'
BETTER_AUTH_URL=http://localhost:4400
EXECUTOR_DISABLE_ANALYTICS=1
ENV
  mv -T /opt/executor/app.env.new /opt/executor/app.env
fi

cat >/usr/local/sbin/executor-update <<'UPDATER'
#!/usr/bin/env bash
set -euo pipefail
umask 077

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

((EUID == 0)) || die "Run executor-update as root."
case "$#:${1:-}" in
  0: | 1:--check-os | 1:--backup | 1:--apply-config | 2:--restore) ;;
  *) die "Usage: executor-update [--check-os | --backup | --apply-config | --restore BACKUP_DIR]" ;;
esac

cd /opt/executor
exec 9>/run/lock/executor-update.lock
flock -n 9 || die "Another Executor maintenance command is running."
unset DOCKER_CONTEXT
export DOCKER_HOST=unix:///var/run/docker.sock
docker info >/dev/null

mode=${1:-}
image_repo=ghcr.io/usefulsoftwareco/executor-selfhost
release_url=https://raw.githubusercontent.com/NumberedThought/executor-proxmox-scripts/main/release.txt
pin_pattern='^([0-9]+\.[0-9]+\.[0-9]+(-beta\.[0-9]+)?) (sha256:[0-9a-f]{64})$'

validate_pin() {
  [[ "$1" =~ $pin_pattern ]] || die "Invalid Executor release pin."
}

container_state() {
  docker inspect --type container --format '{{.State.Status}}' executor
}

wait_ready() {
  local deadline=$((SECONDS + 360)) state
  while (( SECONDS < deadline )); do
    state=$(docker inspect --type container --format '{{.State.Status}}:{{.State.Health.Status}}' executor) || return 1
    case "$state" in
      running:healthy)
        if [[ "$(curl --noproxy '*' -fsS --max-time 30 http://127.0.0.1:4400/health)" == '{"status":"ok"}' ]]; then
          return 0
        fi
        ;;
      exited:* | dead:* | running:unhealthy) return 1 ;;
    esac
    sleep 3
  done
  return 1
}

stage=
backup_stage=
phase=
resume_old=
backup=
# Called by the EXIT trap.
# shellcheck disable=SC2317
cleanup() {
  local status=$?
  if [[ "$phase" == activate ]]; then
    docker update --restart=no executor >/dev/null 2>&1 || true
    if [[ "$(container_state 2>/dev/null)" == running ]]; then
      docker stop -t 60 executor >/dev/null ||
        printf '%s\n' "Stop the candidate before recovery." >&2
    fi
    printf '%s\n' "Executor activation failed. See /opt/executor/migration.pending and docker logs executor." >&2
  elif [[ -n "$resume_old" ]]; then
    if ! docker start executor >/dev/null || ! wait_ready; then
      printf '%s\n' "Executor did not recover after maintenance. Check docker logs executor." >&2
    fi
  fi
  if [[ -n "$backup_stage" ]]; then rm -rf -- "$backup_stage" || true; fi
  if [[ -n "$stage" ]]; then rm -rf -- "$stage" || true; fi
  return "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

stop_existing() {
  local state
  state=$(container_state 2>/dev/null) || return 0
  case "$state" in
    running | restarting) resume_old=1 ;;
    created | exited) return 0 ;;
    *) die "Cannot safely stop Executor in state $state." ;;
  esac
  docker stop -t 60 executor >/dev/null
  [[ "$(docker inspect --type container --format '{{.State.ExitCode}}' executor)" != 137 ]] ||
    die "Executor had to be killed. Start it and let storage recover before taking a backup."
}

backup_installation() {
  [[ -d data && -s release && -f app.applied.env ]] || die "No Executor installation to back up."
  stop_existing
  backup_stage=$(mktemp -d backups/.pending.XXXXXXXX)
  tar --numeric-owner -czf "$backup_stage/data.tar.gz" -C data .
  install -m 0600 -- app.applied.env "$backup_stage/app.env"
  cp -- release "$backup_stage/"
  backup="backups/$(date -u +%Y%m%dT%H%M%SZ).${backup_stage##*.}"
  mv -T -- "$backup_stage" "$backup"
  backup_stage=
  printf 'Backup saved to /opt/executor/%s\n' "$backup"
}

mark_activation() {
  printf 'Target: %s\nBackup: %s\n' "$pin" "${1:-none (initial install)}" >"$stage/migration.pending"
  mv -T -- "$stage/migration.pending" migration.pending
  phase=activate
}

activate() {
  if container_state &>/dev/null; then
    docker rm executor >/dev/null
  fi

  # A candidate may write to PGlite on startup. Keep its automatic restart
  # disabled until readiness passes, including if the LXC reboots mid-update.
  docker run -d --name executor --pull never --init --network host \
    --restart=no --stop-timeout 60 --env-file "$stage/runtime.env" \
    -e HOST=127.0.0.1 -e PORT=4400 -e EXECUTOR_DATA_DIR=/app/data \
    -e EXECUTOR_MOTEL_DATA_DIR=/app/motel-data \
    --mount "type=bind,src=$PWD/data,dst=/app/data" "$image" >/dev/null
  wait_ready || die "Executor did not become healthy. Inspect docker logs --tail 100 executor."
  printf '%s\n' "$pin" >"$stage/release"
  mv -T -- "$stage/runtime.env" app.applied.env
  mv -T -- "$stage/release" release
  rm -- migration.pending
  phase=
  resume_old=
  docker update --restart unless-stopped executor >/dev/null
  printf 'Executor %s is ready.\n' "${pin%% *}"
}

if [[ "$mode" != --restore && -e migration.pending ]]; then
  die "An Executor activation failed or was interrupted. Read /opt/executor/migration.pending and follow the README."
fi

apt_status=0
if [[ "$mode" == --check-os ]]; then
  printf '%s\n' 'Refreshing APT metadata and simulating Debian upgrades.'
  { apt-get -o APT::Update::Error-Mode=any update && apt-get -s upgrade; } || apt_status=$?
  if ((apt_status)); then
    printf 'APT check failed (exit %s). Continuing with Executor.\n' "$apt_status" >&2
  fi
fi

installed=
if [[ "$mode" != --restore && -e release ]]; then
  installed=$(cat release)
  validate_pin "$installed"
fi

if [[ "$mode" == --backup ]]; then
  backup_installation
  if [[ -n "$resume_old" ]]; then
    docker start executor >/dev/null
    resume_old=
    wait_ready || die "Backup saved, but Executor did not become healthy after restart."
  fi
  exit 0
fi

case "$mode" in
  --restore)
    restore=$(realpath -e -- "$2")
    [[ -f "$restore/app.env" && -s "$restore/release" && -s "$restore/data.tar.gz" ]] ||
      die "Backup must contain app.env, release and data.tar.gz."
    pin=$(cat "$restore/release")
    ;;
  --apply-config)
    [[ -n "$installed" ]] || die "No Executor installation to reconfigure."
    pin=$installed
    ;;
  *)
    pin=$(curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 --connect-timeout 15 --max-time 60 "$release_url")
    ;;
esac
validate_pin "$pin"
version=${BASH_REMATCH[1]}
image="$image_repo@${BASH_REMATCH[3]}"

if [[ -n "$installed" && "$mode" != --restore && "$mode" != --apply-config ]]; then
  if [[ "$pin" == "$installed" ]]; then
    if [[ "$(container_state)" != running ]]; then
      docker start executor >/dev/null
    fi
    wait_ready || die "Executor did not become healthy. Inspect docker logs --tail 100 executor."
    docker update --restart unless-stopped executor >/dev/null
    printf 'Executor %s is ready. No newer supported release is available.\n' "$version"
    exit "$apt_status"
  fi
  old_version=${installed%% *}
  # Debian's tilde sorts prereleases before the corresponding final version.
  dpkg --compare-versions "${version/-beta./~beta.}" gt "${old_version/-beta./~beta.}" ||
    die "Refusing to change the installed release to an equal or older version."
fi

# Resolve the image before stopping a working instance. A cached digest also
# allows an offline restore.
if ! docker image inspect "$image" >/dev/null 2>&1; then
  docker pull "$image"
fi
docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$image" |
  grep -Fx -- "EXECUTOR_BUILD_VERSION=$version" >/dev/null ||
  die "The pinned image does not report Executor $version."
stage=$(mktemp -d .maintenance.XXXXXXXX)
if [[ "$mode" == --restore ]]; then
  mkdir -- "$stage/data"
  tar --numeric-owner -xzf "$restore/data.tar.gz" -C "$stage/data"
  install -m 0600 -- "$restore/app.env" "$stage/runtime.env"
  cp -- "$stage/runtime.env" "$stage/app.env"
  stop_existing
  mark_activation "$restore"
  # Retain the replaced data and configuration if the restored copy fails.
  replaced=$(mktemp -d backups/replaced.XXXXXXXX)
  cp -- app.env "$replaced/"
  if [[ -e app.applied.env ]]; then cp -- app.applied.env "$replaced/"; fi
  if [[ -e release ]]; then cp -- release "$replaced/"; fi
  if [[ -d data ]]; then mv -T -- data "$replaced/data"; fi
  printf 'Replaced state saved to /opt/executor/%s\n' "$replaced"
  mv -T -- "$stage/data" data
  mv -T -- "$stage/app.env" app.env
elif [[ -n "$installed" ]]; then
  install -m 0600 -- app.env "$stage/runtime.env"
  backup_installation
  mark_activation "/opt/executor/$backup"
else
  if container_state &>/dev/null; then die "An Executor container exists without an installed release. Check the README."; fi
  install -m 0600 -- app.env "$stage/runtime.env"
  install -d -m 0700 data
  mark_activation
fi

activate
exit "$apt_status"
UPDATER
chmod 0755 /usr/local/sbin/executor-update
umask "$previous_umask"

motd_ssh
customize

# customize writes /usr/bin/update. Replace it after that hook.
cat >/usr/local/bin/update <<'UPDATE'
#!/bin/sh
exec /usr/local/sbin/executor-update --check-os "$@"
UPDATE
chmod 0755 /usr/local/bin/update
install -m 0755 /usr/local/bin/update /usr/bin/update

cleanup_lxc

msg_info "Starting Executor"
$STD /usr/local/sbin/executor-update
msg_ok "Executor is healthy. Use the private setup instructions in the README."
