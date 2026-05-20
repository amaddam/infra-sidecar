#!/usr/bin/env bash

ssh_exec() {
  local user="$1"
  local port="$2"
  local host="$3"
  shift 3

  ssh -o StrictHostKeyChecking=no -o BatchMode=yes -p "${port}" "${user}@${host}" "$@"
}

scp_to() {
  local user="$1"
  local port="$2"
  local source="$3"
  local host="$4"
  local target="$5"

  scp -o StrictHostKeyChecking=no -P "${port}" "${source}" "${user}@${host}:${target}"
}
