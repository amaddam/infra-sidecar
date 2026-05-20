#!/usr/bin/env bash
set -Eeuo pipefail

ACTION="${1:-deploy}"

VERSION="${COMPONENT_VERSION:-${LOONGCOLLECTOR_VERSION:-}}"
REGION="${COMPONENT_REGION:-${LOONGCOLLECTOR_REGION:-}}"
[[ -n "${VERSION}" ]] || { echo "COMPONENT_VERSION is required" >&2; exit 1; }
[[ -n "${REGION}" ]] || { echo "COMPONENT_REGION is required" >&2; exit 1; }

APPLY_MODE="${APPLY_MODE:-reload}"
PIPELINE_NAME="${PIPELINE_NAME:-default}"
BUILD_ID="${BUILD_ID:-manual}"

DEPLOY_HOME="${DEPLOY_HOME:-/home/www/loongcollector-deploy}"
INSTALL_HOME="${INSTALL_HOME:-/home/www/loongcollector}"
STAGE_DIR="${DEPLOY_HOME}/stage"
BACKUP_ROOT="${DEPLOY_HOME}/backups"
if [[ "${BUILD_ID}" == "latest" && -f "${BACKUP_ROOT}/latest_build_id" ]]; then
  BUILD_ID="$(cat "${BACKUP_ROOT}/latest_build_id")"
fi
BACKUP_DIR="${BACKUP_ROOT}/${BUILD_ID}"
MARKER_FILE="${BACKUP_DIR}/deploy_state.env"

RELEASE_ROOT="${INSTALL_HOME}/releases"
RELEASE_DIR="${RELEASE_ROOT}/loongcollector-${VERSION}"
CURRENT_LINK="${INSTALL_HOME}/current"
CONF_DIR="${INSTALL_HOME}/conf"
PIPELINE_CONFIG_DIR="${CONF_DIR}/continuous_pipeline_config/local"
PIPELINE_CONFIG_FILE="${PIPELINE_CONFIG_DIR}/${PIPELINE_NAME}.yaml"
LOGS_DIR="${INSTALL_HOME}/logs"
DATA_DIR="${INSTALL_HOME}/data"
RUN_DIR="${INSTALL_HOME}/run"
SERVICE_NAME="${SERVICE_NAME:-loongcollector-www}"
SYSTEMD_UNIT="${SYSTEMD_UNIT:-/etc/systemd/system/${SERVICE_NAME}.service}"

PACKAGE="${STAGE_DIR}/loongcollector.tar.gz"
NEW_PIPELINE_CONFIG="${STAGE_DIR}/pipeline.yaml"
LEGACY_SYSTEM_SERVICE="/etc/init.d/loongcollectord"
LEGACY_PIPELINE_CONFIG_FILE="/usr/local/ilogtail/user_yaml_config.d/${PIPELINE_NAME}.yaml"

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

current_version() {
  if [[ -f "${INSTALL_HOME}/current_version" ]]; then
    cat "${INSTALL_HOME}/current_version"
    return 0
  fi
  return 1
}

is_installed() {
  [[ -L "${CURRENT_LINK}" && -x "${CURRENT_LINK}/loongcollector" ]]
}

status_check() {
  sudo systemctl is-active --quiet "${SERVICE_NAME}"
  sudo systemctl status "${SERVICE_NAME}" --no-pager -l
}

stop_legacy_service() {
  if [[ -x "${LEGACY_SYSTEM_SERVICE}" ]]; then
    sudo "${LEGACY_SYSTEM_SERVICE}" stop || true
  fi
}

ensure_layout() {
  mkdir -p "${DEPLOY_HOME}" "${STAGE_DIR}" "${BACKUP_ROOT}"
  mkdir -p "${INSTALL_HOME}" "${RELEASE_ROOT}" "${CONF_DIR}" "${PIPELINE_CONFIG_DIR}" "${LOGS_DIR}" "${DATA_DIR}" "${RUN_DIR}"
}

backup_configs() {
  mkdir -p "${BACKUP_DIR}"
  if [[ -f "${PIPELINE_CONFIG_FILE}" ]]; then
    cp -f "${PIPELINE_CONFIG_FILE}" "${BACKUP_DIR}/pipeline.yaml"
  fi
  if [[ -d "${CONF_DIR}/instance_config" ]]; then
    tar -czf "${BACKUP_DIR}/instance_config.tar.gz" -C "${CONF_DIR}" instance_config
  fi
}

write_marker() {
  local before_installed="$1"
  local before_version="$2"
  mkdir -p "${BACKUP_DIR}"
  {
    printf 'BEFORE_INSTALLED=%s\n' "${before_installed}"
    printf 'BEFORE_VERSION=%s\n' "${before_version}"
    printf 'TARGET_VERSION=%s\n' "${VERSION}"
    printf 'APPLY_MODE=%s\n' "${APPLY_MODE}"
    printf 'PIPELINE_NAME=%s\n' "${PIPELINE_NAME}"
  } > "${MARKER_FILE}"
  printf '%s\n' "${BUILD_ID}" > "${BACKUP_ROOT}/latest_build_id"
}

install_or_switch_release() {
  [[ -f "${PACKAGE}" ]] || { log "package not found: ${PACKAGE}"; exit 1; }

  if [[ ! -d "${RELEASE_DIR}" ]]; then
    log "extract LoongCollector package to ${RELEASE_ROOT}"
    tar -xzf "${PACKAGE}" -C "${RELEASE_ROOT}"
  fi

  [[ -x "${RELEASE_DIR}/loongcollector" ]] || { log "binary not found: ${RELEASE_DIR}/loongcollector"; exit 1; }

  if [[ ! -d "${CONF_DIR}/instance_config" ]]; then
    log "initialize conf dir from release package"
    cp -a "${RELEASE_DIR}/conf/." "${CONF_DIR}/"
  fi

  ln -sfn "${RELEASE_DIR}" "${CURRENT_LINK}"
  printf '%s\n' "${VERSION}" > "${INSTALL_HOME}/current_version"
}

write_systemd_unit() {
  local unit_tmp="${STAGE_DIR}/${SERVICE_NAME}.service"
  cat > "${unit_tmp}" <<UNIT
[Unit]
Description=LoongCollector user-home service
After=network.target

[Service]
Type=simple
User=www
WorkingDirectory=${CURRENT_LINK}
Environment=LOONG_CONF_DIR=${CONF_DIR}
Environment=LOONG_LOGS_DIR=${LOGS_DIR}
Environment=LOONG_DATA_DIR=${DATA_DIR}
Environment=LOONG_RUN_DIR=${RUN_DIR}
Environment=LD_LIBRARY_PATH=${CURRENT_LINK}
ExecStart=${CURRENT_LINK}/loongcollector
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
  sudo cp -f "${unit_tmp}" "${SYSTEMD_UNIT}"
  sudo systemctl daemon-reload
  sudo systemctl enable "${SERVICE_NAME}" >/dev/null
}

apply_configs() {
  mkdir -p "${PIPELINE_CONFIG_DIR}"
  cp -f "${NEW_PIPELINE_CONFIG}" "${PIPELINE_CONFIG_FILE}"
  rm -f "${LEGACY_PIPELINE_CONFIG_FILE}" || true
}

restore_configs() {
  mkdir -p "${PIPELINE_CONFIG_DIR}"
  if [[ -f "${BACKUP_DIR}/pipeline.yaml" ]]; then
    cp -f "${BACKUP_DIR}/pipeline.yaml" "${PIPELINE_CONFIG_FILE}"
  else
    rm -f "${PIPELINE_CONFIG_FILE}"
  fi

  if [[ -f "${BACKUP_DIR}/instance_config.tar.gz" ]]; then
    rm -rf "${CONF_DIR}/instance_config"
    tar -xzf "${BACKUP_DIR}/instance_config.tar.gz" -C "${CONF_DIR}"
  fi
}

apply_mode_check() {
  write_systemd_unit
  stop_legacy_service

  case "${APPLY_MODE}" in
    reload)
      if ! sudo systemctl is-active --quiet "${SERVICE_NAME}"; then
        log "service is inactive, start ${SERVICE_NAME}"
        sudo systemctl start "${SERVICE_NAME}"
      else
        log "reload mode: no restart, status check only"
      fi
      status_check
      ;;
    restart)
      log "restart ${SERVICE_NAME}"
      sudo systemctl restart "${SERVICE_NAME}"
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
    sudo systemctl stop "${SERVICE_NAME}" || true
    sudo systemctl disable "${SERVICE_NAME}" >/dev/null 2>&1 || true
    sudo rm -f "${SYSTEMD_UNIT}" || true
    sudo systemctl daemon-reload || true
    rm -f "${CURRENT_LINK}" "${INSTALL_HOME}/current_version"
    return 0
  fi

  if [[ -n "${BEFORE_VERSION}" && "${BEFORE_VERSION}" != "${TARGET_VERSION}" ]]; then
    local before_release="${RELEASE_ROOT}/loongcollector-${BEFORE_VERSION}"
    [[ -x "${before_release}/loongcollector" ]] || { log "previous release missing: ${before_release}"; exit 1; }
    log "rollback binary: switch back to ${BEFORE_VERSION}"
    ln -sfn "${before_release}" "${CURRENT_LINK}"
    printf '%s\n' "${BEFORE_VERSION}" > "${INSTALL_HOME}/current_version"
  fi
}

rollback() {
  log "rollback configs from ${BACKUP_DIR}"
  [[ -d "${BACKUP_DIR}" ]] || { log "backup dir not found: ${BACKUP_DIR}"; exit 1; }
  [[ -f "${MARKER_FILE}" ]] || { log "backup marker not found: ${MARKER_FILE}"; exit 1; }
  rollback_binary_if_needed
  restore_configs
  if [[ -L "${CURRENT_LINK}" ]]; then
    apply_mode_check
  fi
}

deploy() {
  [[ -f "${NEW_PIPELINE_CONFIG}" ]] || { log "pipeline config not found: ${NEW_PIPELINE_CONFIG}"; exit 1; }

  ensure_layout

  local before_installed="false"
  local before_version=""
  if is_installed; then
    before_installed="true"
    before_version="$(current_version || true)"
  fi

  backup_configs
  write_marker "${before_installed}" "${before_version}"

  if ! install_or_switch_release; then
    log "install/switch release failed, start rollback"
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
