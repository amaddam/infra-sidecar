#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR=""
ENV_NAME=""
SERVICE_NAME=""
HOSTS=""
SSH_USER="${SSH_USER:-www}"
SSH_PORT="${SSH_PORT:-4331}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --root) ROOT_DIR="$2"; shift 2 ;;
    --env) ENV_NAME="$2"; shift 2 ;;
    --service) SERVICE_NAME="$2"; shift 2 ;;
    --hosts) HOSTS="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

[[ -n "${ROOT_DIR}" ]] || { echo "--root is required" >&2; exit 1; }
[[ -n "${ENV_NAME}" ]] || { echo "--env is required" >&2; exit 1; }
[[ -n "${SERVICE_NAME}" ]] || { echo "--service is required" >&2; exit 1; }
[[ -n "${HOSTS}" ]] || { echo "--hosts is required" >&2; exit 1; }

source "${ROOT_DIR}/common/lib/log.sh"
source "${ROOT_DIR}/common/lib/ssh.sh"
source "${ROOT_DIR}/common/lib/inventory.sh"

INVENTORY_FILE="${ROOT_DIR}/inventories/${ENV_NAME}/${SERVICE_NAME}.txt"
IFS=',' read -r -a TARGET_HOSTS <<< "${HOSTS}"
assert_hosts_in_inventory "${INVENTORY_FILE}" "${TARGET_HOSTS[@]}"

for host in "${TARGET_HOSTS[@]}"; do
  log_info "status ${host}"
  ssh_exec "${SSH_USER}" "${SSH_PORT}" "${host}" "sudo systemctl status loongcollector-www --no-pager -l; if [ -f /home/www/loongcollector/current_version ]; then echo current_version=\$(cat /home/www/loongcollector/current_version); fi"
done
