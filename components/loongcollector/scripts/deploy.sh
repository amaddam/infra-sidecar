#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR=""
ENV_NAME=""
SERVICE_NAME=""
HOSTS=""
SSH_USER="${SSH_USER:-www}"
SSH_PORT="${SSH_PORT:-4331}"
VERSION="${COMPONENT_VERSION:-${LOONGCOLLECTOR_VERSION:-3.3.2}}"
REGION="${COMPONENT_REGION:-${LOONGCOLLECTOR_REGION:-cn-shanghai}}"
APPLY_MODE="${APPLY_MODE:-reload}"
BUILD_ID="${BUILD_ID:-manual}"
DRY_RUN="${DRY_RUN:-false}"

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

# shellcheck source=../../../common/lib/log.sh
source "${ROOT_DIR}/common/lib/log.sh"
# shellcheck source=../../../common/lib/ssh.sh
source "${ROOT_DIR}/common/lib/ssh.sh"
# shellcheck source=../../../common/lib/inventory.sh
source "${ROOT_DIR}/common/lib/inventory.sh"

INVENTORY_FILE="${ROOT_DIR}/inventories/${ENV_NAME}/${SERVICE_NAME}.txt"
COMPONENT_DIR="${ROOT_DIR}/components/loongcollector"
WORK_DIR="${ROOT_DIR}/.work/loongcollector/${ENV_NAME}/${SERVICE_NAME}/${BUILD_ID}"
PACKAGE_CACHE="${ROOT_DIR}/.cache/loongcollector/${VERSION}/loongcollector-${VERSION}.linux-amd64.tar.gz"
PACKAGE_URL="https://loongcollector-community-edition.oss-cn-shanghai.aliyuncs.com/${VERSION}/loongcollector-${VERSION}.linux-amd64.tar.gz"

IFS=',' read -r -a TARGET_HOSTS <<< "${HOSTS}"
assert_hosts_in_inventory "${INVENTORY_FILE}" "${TARGET_HOSTS[@]}"

mkdir -p "${WORK_DIR}" "$(dirname "${INSTALLER_CACHE}")"
bash "${COMPONENT_DIR}/scripts/render_config.sh" \
  --root "${ROOT_DIR}" \
  --env "${ENV_NAME}" \
  --service "${SERVICE_NAME}" \
  --output "${WORK_DIR}/pipeline.yaml"
PIPELINE_NAME="$(awk -F': *' '$1 ~ /^[[:space:]]*name$/ { print $2; exit }' "${ROOT_DIR}/services/${SERVICE_NAME}/loongcollector/${ENV_NAME}/collector.yaml")"
[[ -n "${PIPELINE_NAME}" ]] || die "pipeline.name is required"

log_info "env=${ENV_NAME} service=${SERVICE_NAME} version=${VERSION} apply_mode=${APPLY_MODE}"
log_info "hosts=${HOSTS}"
log_info "package=${PACKAGE_URL}"

if [[ "${DRY_RUN}" == "true" ]]; then
  log_info "DRY_RUN=true, skip ssh/scp/install"
  exit 0
fi

if [[ ! -f "${PACKAGE_CACHE}" ]]; then
  log_info "download package"
  mkdir -p "$(dirname "${PACKAGE_CACHE}")"
  curl -fsSL "${PACKAGE_URL}" -o "${PACKAGE_CACHE}"
fi

for host in "${TARGET_HOSTS[@]}"; do
  log_info "deploy ${host}"
  ssh_exec "${SSH_USER}" "${SSH_PORT}" "${host}" "mkdir -p '/home/www/loongcollector-deploy/stage'"
  scp_to "${SSH_USER}" "${SSH_PORT}" "${PACKAGE_CACHE}" "${host}" "/home/www/loongcollector-deploy/stage/loongcollector.tar.gz"
  scp_to "${SSH_USER}" "${SSH_PORT}" "${WORK_DIR}/pipeline.yaml" "${host}" "/home/www/loongcollector-deploy/stage/pipeline.yaml"
  scp_to "${SSH_USER}" "${SSH_PORT}" "${COMPONENT_DIR}/scripts/remote_apply.sh" "${host}" "/home/www/loongcollector-deploy/stage/remote_apply.sh"

  ssh_exec "${SSH_USER}" "${SSH_PORT}" "${host}" \
    "chmod +x '/home/www/loongcollector-deploy/stage/remote_apply.sh' && COMPONENT_VERSION='${VERSION}' COMPONENT_REGION='${REGION}' APPLY_MODE='${APPLY_MODE}' BUILD_ID='${BUILD_ID}' PIPELINE_NAME='${PIPELINE_NAME}' bash '/home/www/loongcollector-deploy/stage/remote_apply.sh' deploy"
done
