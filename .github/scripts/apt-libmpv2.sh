#!/usr/bin/env bash
set -euo pipefail

# Bounded APT setup for libmpv2 on Ubuntu CI runners.
# Subcommands:
#   update                 - Bounded `apt-get update` with Azure mirror fallback.
#   cache-key              - Compute deterministic cache key from resolved libmpv2 URIs.
#   install <cache_dir>    - Install libmpv2 under a hard 4-minute ceiling using cached .debs,
#                            bounded network timeouts, retry/mirror fallback, and ldconfig verification.

readonly HARD_LIMIT_SECS="${APT_LIBMPV2_MAX_SECONDS:-240}"
readonly UPDATE_ATTEMPT_SECS="${APT_LIBMPV2_UPDATE_ATTEMPT_SECONDS:-45}"
readonly ATTEMPT1_DOWNLOAD_SECS="${APT_LIBMPV2_ATTEMPT1_SECONDS:-90}"
readonly ARCHIVES_DIR="${APT_LIBMPV2_ARCHIVES_DIR:-/var/cache/apt/archives}"
readonly FALLBACK_MIRROR="${APT_LIBMPV2_FALLBACK_MIRROR:-archive.ubuntu.com}"
readonly SUDO_CMD="${APT_LIBMPV2_SUDO-sudo}"

readonly APT_NET_OPTS=(
  -o Acquire::ForceIPv4=true
  -o Acquire::http::Timeout=15
  -o Acquire::https::Timeout=15
  -o Acquire::Retries=2
)

run_privileged() {
  if [ -n "$SUDO_CMD" ]; then
    "$SUDO_CMD" "$@"
  else
    "$@"
  fi
}

log_info() {
  printf '[apt-libmpv2] %s\n' "$*"
}

log_err() {
  printf '[apt-libmpv2] ERROR: %s\n' "$*" >&2
}

source_files() {
  if [ -n "${APT_LIBMPV2_SOURCES_FILES:-}" ]; then
    # Space-separated override used by tests.
    # shellcheck disable=SC2086
    printf '%s\n' $APT_LIBMPV2_SOURCES_FILES
  else
    printf '%s\n' /etc/apt/sources.list.d/ubuntu.sources /etc/apt/sources.list
  fi
}

switch_from_azure_mirror() {
  local switched=1
  local file
  while IFS= read -r file; do
    [ -f "$file" ] || continue
    if grep -q 'azure\.archive\.ubuntu\.com' "$file"; then
      run_privileged sed -i.bak "s|azure\\.archive\\.ubuntu\\.com|${FALLBACK_MIRROR}|g" "$file"
      run_privileged rm -f "${file}.bak"
      log_info "Switched APT mirror in $file from azure.archive.ubuntu.com to $FALLBACK_MIRROR"
      switched=0
    fi
  done < <(source_files)
  return "$switched"
}

remaining_secs() {
  local deadline_ts="$1"
  local now_ts
  now_ts="$(date +%s)"
  local rem=$((deadline_ts - now_ts))
  if [ "$rem" -le 0 ]; then
    return 1
  fi
  printf '%s\n' "$rem"
}

cmd_update() {
  local start_ts elapsed rc
  start_ts="$(date +%s)"

  log_info "Running bounded apt-get update (attempt 1, timeout=${UPDATE_ATTEMPT_SECS}s)"
  if run_privileged timeout --foreground "${UPDATE_ATTEMPT_SECS}s" \
    apt-get "${APT_NET_OPTS[@]}" update; then
    elapsed=$(( $(date +%s) - start_ts ))
    log_info "apt-get update succeeded in ${elapsed}s"
    return 0
  else
    rc=$?
  fi

  elapsed=$(( $(date +%s) - start_ts ))
  log_err "apt-get update attempt 1 failed (exit=${rc}) after ${elapsed}s"

  if switch_from_azure_mirror; then
    log_info "Retrying apt-get update against ${FALLBACK_MIRROR} (timeout=${UPDATE_ATTEMPT_SECS}s)"
  else
    log_info "Retrying apt-get update (attempt 2, timeout=${UPDATE_ATTEMPT_SECS}s)"
  fi

  if run_privileged timeout --foreground "${UPDATE_ATTEMPT_SECS}s" \
    apt-get "${APT_NET_OPTS[@]}" update; then
    elapsed=$(( $(date +%s) - start_ts ))
    log_info "apt-get update succeeded on retry in ${elapsed}s"
    return 0
  else
    rc=$?
  fi

  elapsed=$(( $(date +%s) - start_ts ))
  log_err "apt-get update failed after retry (exit=${rc}, elapsed=${elapsed}s)"
  return 1
}

cmd_cache_key() {
  local os_id="ubuntu"
  if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    os_id="$(. /etc/os-release && printf '%s-%s' "${ID:-ubuntu}" "${VERSION_ID:-unknown}")"
  fi
  local arch
  arch="$(dpkg --print-architecture)"

  local uris hash prefix key
  uris="$(apt-get --print-uris -y --no-install-recommends install libmpv2)"
  hash="$(printf '%s\n' "$uris" | LC_ALL=C sort | sha256sum | awk '{print $1}')"
  prefix="libmpv2-apt-${os_id}-${arch}-"
  key="${prefix}${hash}"

  log_info "Resolved libmpv2 APT cache key: ${key}"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
      printf 'key=%s\n' "$key"
      printf 'restore-key=%s\n' "$prefix"
    } >> "$GITHUB_OUTPUT"
  else
    printf 'key=%s\nrestore-key=%s\n' "$key" "$prefix"
  fi
}

cmd_install() {
  local cache_dir="${1:?cache directory path is required}"
  local start_ts deadline_ts elapsed rem budget rc
  start_ts="$(date +%s)"
  deadline_ts=$((start_ts + HARD_LIMIT_SECS))

  mkdir -p "$cache_dir"

  # Capture exact required .deb filenames before staging cache so only needed files are staged.
  local required_debs=()
  local deb_name
  while IFS= read -r deb_name; do
    [ -n "$deb_name" ] && required_debs+=("$deb_name")
  done < <(apt-get --print-uris -y --no-install-recommends install libmpv2 | awk 'NF >= 2 {print $2}')

  local staged=0
  if [ "${#required_debs[@]}" -gt 0 ]; then
    for deb_name in "${required_debs[@]}"; do
      if [ -f "${cache_dir}/${deb_name}" ]; then
        run_privileged cp -n "${cache_dir}/${deb_name}" "${ARCHIVES_DIR}/"
        staged=$((staged + 1))
      fi
    done
  fi
  log_info "Staged ${staged}/${#required_debs[@]} cached .deb archives into ${ARCHIVES_DIR}"

  # Phase 1: Bounded download of any uncached .deb packages.
  if ! rem="$(remaining_secs "$deadline_ts")"; then
    log_err "libmpv2 installation exceeded hard ${HARD_LIMIT_SECS}s ceiling before download"
    return 1
  fi
  budget="$rem"
  if [ "$budget" -gt "$ATTEMPT1_DOWNLOAD_SECS" ]; then
    budget="$ATTEMPT1_DOWNLOAD_SECS"
  fi

  log_info "Downloading libmpv2 packages (attempt 1, timeout=${budget}s, ceiling=${HARD_LIMIT_SECS}s)"
  if run_privileged timeout --foreground "${budget}s" \
    env DEBIAN_FRONTEND=noninteractive \
    apt-get "${APT_NET_OPTS[@]}" -o APT::Keep-Downloaded-Packages=true \
    install -y -d --no-install-recommends libmpv2; then
    :
  else
    rc=$?
    elapsed=$(( $(date +%s) - start_ts ))
    log_err "libmpv2 download attempt 1 failed (exit=${rc}) after ${elapsed}s"

    if ! rem="$(remaining_secs "$deadline_ts")"; then
      log_err "libmpv2 installation exceeded hard ${HARD_LIMIT_SECS}s ceiling after attempt 1"
      return 1
    fi

    if switch_from_azure_mirror; then
      local upd_budget="$rem"
      if [ "$upd_budget" -gt "$UPDATE_ATTEMPT_SECS" ]; then
        upd_budget="$UPDATE_ATTEMPT_SECS"
      fi
      log_info "Refreshing package index on ${FALLBACK_MIRROR} (timeout=${upd_budget}s)"
      if ! run_privileged timeout --foreground "${upd_budget}s" \
        apt-get "${APT_NET_OPTS[@]}" update; then
        elapsed=$(( $(date +%s) - start_ts ))
        log_err "Fallback apt-get update on ${FALLBACK_MIRROR} failed after ${elapsed}s"
        return 1
      fi
    fi

    if ! rem="$(remaining_secs "$deadline_ts")"; then
      log_err "libmpv2 installation exceeded hard ${HARD_LIMIT_SECS}s ceiling before retry"
      return 1
    fi

    log_info "Retrying libmpv2 package download (attempt 2, timeout=${rem}s)"
    if ! run_privileged timeout --foreground "${rem}s" \
      env DEBIAN_FRONTEND=noninteractive \
      apt-get "${APT_NET_OPTS[@]}" -o APT::Keep-Downloaded-Packages=true \
      install -y -d --no-install-recommends libmpv2; then
      rc=$?
      elapsed=$(( $(date +%s) - start_ts ))
      log_err "libmpv2 download failed on retry (exit=${rc}, elapsed=${elapsed}s, ceiling=${HARD_LIMIT_SECS}s)"
      return 1
    fi
  fi

  # Persist only current downloaded archives into the runner-owned cache dir.
  rm -f "${cache_dir}"/*.deb
  shopt -s nullglob
  local archive_debs=("${ARCHIVES_DIR}"/*.deb)
  shopt -u nullglob
  if [ "${#archive_debs[@]}" -gt 0 ]; then
    run_privileged cp -f "${archive_debs[@]}" "${cache_dir}/"
    run_privileged chown "$(id -u):$(id -g)" "${cache_dir}"/*.deb
    chmod 0644 "${cache_dir}"/*.deb
    log_info "Saved ${#archive_debs[@]} .deb archives to ${cache_dir}"
  fi

  # Phase 2: Local installation from downloaded archives within the same hard ceiling.
  if ! rem="$(remaining_secs "$deadline_ts")"; then
    log_err "libmpv2 installation exceeded hard ${HARD_LIMIT_SECS}s ceiling before unpack"
    return 1
  fi

  log_info "Unpacking and configuring libmpv2 locally (timeout=${rem}s)"
  if ! run_privileged timeout --foreground "${rem}s" \
    env DEBIAN_FRONTEND=noninteractive \
    apt-get install -y --no-download --no-install-recommends libmpv2; then
    rc=$?
    elapsed=$(( $(date +%s) - start_ts ))
    log_err "libmpv2 local installation failed (exit=${rc}, elapsed=${elapsed}s, ceiling=${HARD_LIMIT_SECS}s)"
    return 1
  fi

  if ! ldconfig -p | grep -q 'libmpv\.so\.2'; then
    log_err "libmpv.so.2 was not found in ldconfig cache after installation"
    return 1
  fi

  elapsed=$(( $(date +%s) - start_ts ))
  log_info "libmpv2 installed and verified in ${elapsed}s (ceiling=${HARD_LIMIT_SECS}s)"
}

main() {
  local cmd="${1:-}"
  shift || true
  case "$cmd" in
    update)
      cmd_update "$@"
      ;;
    cache-key)
      cmd_cache_key "$@"
      ;;
    install)
      cmd_install "$@"
      ;;
    *)
      log_err "Unknown subcommand '${cmd}'. Expected: update | cache-key | install <cache_dir>"
      return 2
      ;;
  esac
}

main "$@"
