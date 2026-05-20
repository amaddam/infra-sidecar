#!/usr/bin/env bash

load_inventory_hosts() {
  local inventory_file="$1"
  [[ -f "${inventory_file}" ]] || die "inventory file not found: ${inventory_file}"

  awk '
    /^[[:space:]]*$/ { next }
    /^[[:space:]]*#/ { next }
    { print $1 }
  ' "${inventory_file}"
}

assert_hosts_in_inventory() {
  local inventory_file="$1"
  shift
  local host
  local all_hosts

  all_hosts="$(load_inventory_hosts "${inventory_file}")"
  for host in "$@"; do
    if ! printf '%s\n' "${all_hosts}" | grep -Fxq "${host}"; then
      die "host is not in inventory ${inventory_file}: ${host}"
    fi
  done
}
