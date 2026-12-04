#!/usr/bin/env bash
# Copyright (c) 2021-2026 community-scripts ORG
# Author: NumberedThought
# License: MIT | https://github.com/community-scripts/core/raw/main/LICENSE
# Source: https://github.com/UsefulSoftwareCo/executor

_CS_DEFAULT_URL="${_CS_DEFAULT_URL:-https://raw.githubusercontent.com/NumberedThought/executor-proxmox-scripts/main}"
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
if [[ -f "$_cs_boot" ]]; then
  # shellcheck disable=SC1090
  source "$_cs_boot" || exit 1
else
  _cs_engine=$(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func") || exit 1
  # shellcheck disable=SC1091
  source /dev/stdin <<<"$_cs_engine" || exit 1
  unset _cs_engine
fi

APP="Executor"
var_tags="${var_tags:-development;docker}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-4096}"
var_disk="${var_disk:-24}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"
var_nesting="${var_nesting:-1}"
var_keyctl="${var_keyctl:-1}"

header_info "$APP"
variables
color
catch_errors

update_script() {
  header_info
  check_container_storage
  check_container_resources
  if [[ ! -x /usr/local/sbin/executor-update ]]; then
    msg_error "No Executor installation found."
    exit 1
  fi
  /usr/local/sbin/executor-update --check-os
  exit $?
}

start
build_container
description

msg_ok "Executor is ready on the container's loopback address."
printf '%s\n' \
  "Use a private SSH tunnel and open http://localhost:4400 to create the first owner." \
  "See https://github.com/NumberedThought/executor-proxmox-scripts#first-owner-setup" \
  "Run update as root inside the container to check for Debian and Executor updates."
