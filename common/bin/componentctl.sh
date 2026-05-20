#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

usage() {
  cat >&2 <<'USAGE'
Usage:
  componentctl.sh <component> <action> --env <env> --service <service> [args...]

Example:
  componentctl.sh loongcollector render_config --env prod --service sv-manger
USAGE
}

if [[ $# -lt 2 ]]; then
  usage
  exit 1
fi

COMPONENT="$1"
ACTION="$2"
shift 2

SCRIPT="${ROOT_DIR}/components/${COMPONENT}/scripts/${ACTION}.sh"
if [[ ! -f "${SCRIPT}" ]]; then
  echo "component action not found: ${SCRIPT}" >&2
  exit 1
fi

exec bash "${SCRIPT}" --root "${ROOT_DIR}" "$@"
