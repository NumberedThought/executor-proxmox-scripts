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

# Use the same script repository as the LXC installer.
executor_scripts_url=${COMMUNITY_SCRIPTS_URL:-https://raw.githubusercontent.com/NumberedThought/executor-proxmox-scripts/main}
updater_tmp=$(mktemp /usr/local/sbin/.executor-update.XXXXXXXX)
if curl --proto "=https" --proto-redir "=https" -fsSL --retry 3 --connect-timeout 15 --max-time 60 \
  -o "$updater_tmp" "$executor_scripts_url/install/executor-update.sh" &&
  [[ -s "$updater_tmp" ]] && bash -n "$updater_tmp" && chmod 0755 "$updater_tmp" &&
  mv -T -- "$updater_tmp" /usr/local/sbin/executor-update; then
  umask "$previous_umask"
else
  rm -f -- "$updater_tmp"
  msg_error "Could not install the Executor updater."
  exit 1
fi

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
