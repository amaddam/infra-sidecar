#!/usr/bin/env bash
set -Eeuo pipefail

ACTION="${1:-deploy}"

VERSION="${COMPONENT_VERSION:-${LOONGCOLLECTOR_VERSION:-}}"
REGION="${COMPONENT_REGION:-${LOONGCOLLECTOR_REGION:-}}"
[[ -n "${VERSION}" ]] || { echo "COMPONENT_VERSION is required" >&2; exit 1; }
[[ -n "${REGION}" ]] || { echo "COMPONENT_REGION is required" >&2; exit 1; }
APPLY_MODE="${APPLY_MODE:-reload}"
BUILD_ID="${BUILD_ID:-manual}"
DEPLOY_HOME="${DEPLOY_HOME:-/home/www/loongcollector-deploy}"
STAGE_DIR="${DEPLOY_HOME}/stage"
if [[ "${BUILD_ID}" == "latest" && -f "${DEPLOY_HOME}/backups/latest_build_id" ]]; then
  BUILD_ID="$(cat "${DEPLOY_HOME}/backups/latest_build_id")"
fi
BACKUP_DIR="${DEPLOY_HOME}/backups/${BUILD_ID}"
SERVICE_COMMAND="${SERVICE_COMMAND:-/etc/init.d/loongcollectord}"
APP_INFO_FILE="${APP_INFO_FILE:-/usr/local/ilogtail/app_info.json}"
PIPELINE_CONFIG_DIR="${PIPELINE_CONFIG_DIR:-/usr/local/ilogtail/user_yaml_config.d}"
PIPELINE_CONFIG_FILE="${PIPELINE_CONFIG_FILE:-/usr/local/ilogtail/user_yaml_config.d/sv-manger-supplier-price.yaml}"
RUNTIME_CONFIG_FILE="${RUNTIME_CONFIG_FILE:-/usr/local/ilogtail/ilogtail_config.json}"
INSTALLER="${STAGE_DIR}/loongcollector.sh"
NEW_PIPELINE_CONFIG="${STAGE_DIR}/pipeline.yaml"
NEW_RUNTIME_CONFIG="${STAGE_DIR}/ilogtail_config.json"
MARKER_FILE="${BACKUP_DIR}/deploy_state.env"

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

status_check() {
  sudo "${SERVICE_COMMAND}" status
}

current_version() {
  if [[ ! -f "${APP_INFO_FILE}" ]]; then
    return 1
  fi
  grep -oE '"loongcollector_version"[[:space:]]*:[[:space:]]*"[^"]+"' "${APP_INFO_FILE}" \
    | sed -E 's/.*"([^"]+)".*/\1/' \
    | head -n 1
}

is_installed() {
  [[ -x "${SERVICE_COMMAND}" ]] || [[ -f "${APP_INFO_FILE}" ]]
}

backup_configs() {
  sudo mkdir -p "${BACKUP_DIR}"
  if [[ -f "${PIPELINE_CONFIG_FILE}" ]]; then
    sudo cp -f "${PIPELINE_CONFIG_FILE}" "${BACKUP_DIR}/pipeline.yaml"
  fi
  if [[ -f "${RUNTIME_CONFIG_FILE}" ]]; then
    sudo cp -f "${RUNTIME_CONFIG_FILE}" "${BACKUP_DIR}/ilogtail_config.json"
  fi
  if [[ -f "${APP_INFO_FILE}" ]]; then
    sudo cp -f "${APP_INFO_FILE}" "${BACKUP_DIR}/app_info.json"
  fi
}

write_marker() {
  local before_installed="$1"
  local before_version="$2"
  sudo mkdir -p "${BACKUP_DIR}"
  {
    printf 'BEFORE_INSTALLED=%s\n' "${before_installed}"
    printf 'BEFORE_VERSION=%s\n' "${before_version}"
    printf 'TARGET_VERSION=%s\n' "${VERSION}"
    printf 'APPLY_MODE=%s\n' "${APPLY_MODE}"
  } | sudo tee "${MARKER_FILE}" >/dev/null
  printf '%s\n' "${BUILD_ID}" | sudo tee "${DEPLOY_HOME}/backups/latest_build_id" >/dev/null
}

install_or_upgrade() {
  local before_version="$1"
  sudo chmod +x "${INSTALLER}"

  if [[ -z "${before_version}" ]]; then
    log "install LoongCollector ${VERSION}"
    sudo "${INSTALLER}" install "${REGION}" -v "${VERSION}"
    return
  fi

  if [[ "${before_version}" == "${VERSION}" ]]; then
    log "LoongCollector ${VERSION} already installed, skip binary change"
    return
  fi

  log "upgrade LoongCollector ${before_version} -> ${VERSION}"
  sudo "${INSTALLER}" upgrade "${REGION}" -v "${VERSION}"
}

apply_configs() {
  sudo mkdir -p "${PIPELINE_CONFIG_DIR}"
  sudo cp -f "${NEW_PIPELINE_CONFIG}" "${PIPELINE_CONFIG_FILE}"
  if [[ -f "${NEW_RUNTIME_CONFIG}" ]]; then
    sudo cp -f "${NEW_RUNTIME_CONFIG}" "${RUNTIME_CONFIG_FILE}"
  fi
}

restore_configs() {
  if [[ -f "${BACKUP_DIR}/pipeline.yaml" ]]; then
    sudo mkdir -p "${PIPELINE_CONFIG_DIR}"
    sudo cp -f "${BACKUP_DIR}/pipeline.yaml" "${PIPELINE_CONFIG_FILE}"
  else
    sudo rm -f "${PIPELINE_CONFIG_FILE}"
  fi

  if [[ -f "${BACKUP_DIR}/ilogtail_config.json" ]]; then
    sudo cp -f "${BACKUP_DIR}/ilogtail_config.json" "${RUNTIME_CONFIG_FILE}"
  fi
}

apply_mode_check() {
  case "${APPLY_MODE}" in
    reload)
      log "reload mode: no restart, status check only"
      status_check
      ;;
    restart)
      log "restart LoongCollector"
      sudo "${SERVICE_COMMAND}" restart
      status_check
      ;;
    *)
      log "unsupported APPLY_MODE: ${APPLY_MODE}"
      return 1
      ;;
  esac
}

rollback_binary_if_needed() {
  [[ -f "${MARKER_FILE}" ]] || return 0
  # shellcheck disable=SC1090
  source "${MARKER_FILE}"

  if [[ "${BEFORE_INSTALLED}" == "false" ]]; then
    log "rollback binary: target was not installed before deploy"
    sudo chmod +x "${INSTALLER}" || true
    sudo "${INSTALLER}" uninstall || true
    sudo "${SERVICE_COMMAND}" stop || true
    return 0
  fi

  if [[ -n "${BEFORE_VERSION}" && "${BEFORE_VERSION}" != "${TARGET_VERSION}" ]]; then
    log "rollback binary: try upgrade back to ${BEFORE_VERSION}"
    sudo chmod +x "${INSTALLER}"
    sudo "${INSTALLER}" upgrade "${REGION}" -v "${BEFORE_VERSION}"
  fi
}

rollback() {
  log "rollback configs from ${BACKUP_DIR}"
  [[ -d "${BACKUP_DIR}" ]] || { log "backup dir not found: ${BACKUP_DIR}"; exit 1; }
  [[ -f "${MARKER_FILE}" ]] || { log "backup marker not found: ${MARKER_FILE}"; exit 1; }
  rollback_binary_if_needed
  restore_configs
  apply_mode_check
}

deploy() {
  [[ -f "${INSTALLER}" ]] || { log "installer not found: ${INSTALLER}"; exit 1; }
  [[ -f "${NEW_PIPELINE_CONFIG}" ]] || { log "pipeline config not found: ${NEW_PIPELINE_CONFIG}"; exit 1; }

  local before_installed="false"
  local before_version=""
  if is_installed; then
    before_installed="true"
    before_version="$(current_version || true)"
  fi

  backup_configs
  write_marker "${before_installed}" "${before_version}"

  if ! install_or_upgrade "${before_version}"; then
    log "install/upgrade failed, start rollback"
    rollback || true
    exit 1
  fi

  apply_configs
  if ! apply_mode_check; then
    log "apply failed, start rollback"
    rollback || true
    exit 1
  fi

  log "deploy success"
}

case "${ACTION}" in
  deploy) deploy ;;
  rollback) rollback ;;
  status) status_check ;;
  *) log "unknown action: ${ACTION}"; exit 1 ;;
esac
