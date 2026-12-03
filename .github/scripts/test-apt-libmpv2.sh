#!/usr/bin/env bash
set -euo pipefail

# Deterministic unit tests for .github/scripts/apt-libmpv2.sh (zero sleeps, stubbed APT binaries).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="${SCRIPT_DIR}/apt-libmpv2.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

setup_case() {
  local name="$1"
  local case_dir="${TMP_ROOT}/${name}"
  mkdir -p "${case_dir}/bin" "${case_dir}/archives" "${case_dir}/cache" "${case_dir}/etc"

  cat > "${case_dir}/etc/apt-mirrors.txt" <<'EOF'
https://azure.archive.ubuntu.com/ubuntu/	priority:1
EOF

  # Stub timeout: rejects `--foreground` (must signal process group), parses -k <grace>,
  # records budget, and execs target command.
  cat > "${case_dir}/bin/timeout" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
while [ $# -gt 0 ]; do
  case "$1" in
    --foreground)
      echo "unexpected --foreground flag on timeout" >&2
      exit 98
      ;;
    -k|--kill-after) shift 2 ;;
    -k*) shift ;;
    *) break ;;
  esac
done
budget="$1"
shift
printf 'timeout:%s:%s\n' "$budget" "$*" >> "${TEST_LOG}"
exec "$@"
EOF
  chmod +x "${case_dir}/bin/timeout"

  # Stub dpkg for cache-key
  cat > "${case_dir}/bin/dpkg" <<'EOF'
#!/usr/bin/env bash
echo "amd64"
EOF
  chmod +x "${case_dir}/bin/dpkg"

  # Stub chown (no-op for unprivileged test runs)
  cat > "${case_dir}/bin/chown" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "${case_dir}/bin/chown"

  # Stub ldconfig emitting >100 KB of output to exercise SIGPIPE safety under `set -o pipefail`.
  cat > "${case_dir}/bin/ldconfig" <<'EOF'
#!/usr/bin/env bash
if [ "${FAKE_LDCONFIG_MISSING:-0}" != "1" ]; then
  echo "	libmpv.so.2 (libc6,x86-64) => /lib/x86_64-linux-gnu/libmpv.so.2"
fi
i=0
while [ "$i" -lt 2000 ]; do
  echo "	libdummy${i}.so.0 (libc6,x86-64) => /lib/x86_64-linux-gnu/libdummy${i}.so.0"
  i=$((i + 1))
done
EOF
  chmod +x "${case_dir}/bin/ldconfig"

  # Stub apt-get with controllable behavior via env vars, including prose lines in --print-uris.
  cat > "${case_dir}/bin/apt-get" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'apt-get:%s\n' "$*" >> "${TEST_LOG}"

case " $* " in
  *" --print-uris "*)
    mirror="${FAKE_URI_MIRROR:-http://azure.archive.ubuntu.com}"
    echo "Reading package lists..."
    echo "8 upgraded, 91 newly installed, 0 to remove and 50 not upgraded."
    echo "'${mirror}/ubuntu/pool/universe/m/mpv/libmpv2_0.37.0-1_amd64.deb' libmpv2_0.37.0-1_amd64.deb 12345 SHA256:abcd"
    exit 0
    ;;
  *" update "*)
    count_file="${TEST_STATE}/update_count"
    n=$(( $(cat "$count_file" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$count_file"
    if [ "${FAKE_UPDATE_FAIL_ONCE:-0}" = "1" ] && [ "$n" -eq 1 ]; then
      exit 124
    fi
    exit 0
    ;;
  *" -d "*)
    count_file="${TEST_STATE}/download_count"
    n=$(( $(cat "$count_file" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$count_file"
    if [ "${FAKE_DOWNLOAD_FAIL_ONCE:-0}" = "1" ] && [ "$n" -eq 1 ]; then
      exit 124
    fi
    if [ "${FAKE_DOWNLOAD_ALWAYS_FAIL:-0}" = "1" ]; then
      exit 124
    fi
    touch "${APT_LIBMPV2_ARCHIVES_DIR}/libmpv2_0.37.0-1_amd64.deb"
    exit 0
    ;;
  *" --no-download "*)
    if [ ! -f "${APT_LIBMPV2_ARCHIVES_DIR}/libmpv2_0.37.0-1_amd64.deb" ]; then
      echo "missing archive for --no-download" >&2
      exit 100
    fi
    exit 0
    ;;
esac
echo "unexpected apt-get args: $*" >&2
exit 99
EOF
  chmod +x "${case_dir}/bin/apt-get"

  printf '%s\n' "$case_dir"
}

run_case_env() {
  local case_dir="$1"
  shift
  env \
    PATH="${case_dir}/bin:${PATH}" \
    GITHUB_OUTPUT="" \
    TEST_LOG="${case_dir}/calls.log" \
    TEST_STATE="${case_dir}" \
    APT_LIBMPV2_SUDO="" \
    APT_LIBMPV2_ARCHIVES_DIR="${case_dir}/archives" \
    APT_LIBMPV2_SOURCES_FILES="${case_dir}/etc/apt-mirrors.txt" \
    "$@"
}

test_cache_hit_and_install() {
  local d
  d="$(setup_case cache_hit)"
  printf 'cached-deb' > "${d}/cache/libmpv2_0.37.0-1_amd64.deb"
  printf 'unrelated-deb' > "${d}/archives/unrelated_1.0_amd64.deb"

  run_case_env "$d" "$TARGET" install "${d}/cache"

  test -f "${d}/archives/libmpv2_0.37.0-1_amd64.deb"
  test -f "${d}/cache/libmpv2_0.37.0-1_amd64.deb"
  if [ -f "${d}/cache/unrelated_1.0_amd64.deb" ]; then
    echo "unexpected unrelated archive persisted into cache" >&2
    return 1
  fi
  grep -q 'timeout:45s:' "${d}/calls.log"
  grep -q -- '--no-download' "${d}/calls.log"
  echo "PASS: test_cache_hit_and_install"
}

test_attempt1_timeout_falls_back_from_azure_mirror() {
  local d
  d="$(setup_case fallback)"

  run_case_env "$d" FAKE_DOWNLOAD_FAIL_ONCE=1 "$TARGET" install "${d}/cache"

  grep -q 'http://archive.ubuntu.com/ubuntu/' "${d}/etc/apt-mirrors.txt"
  if grep -q 'azure.archive.ubuntu.com' "${d}/etc/apt-mirrors.txt"; then
    echo "expected azure.archive.ubuntu.com to be replaced" >&2
    return 1
  fi
  grep -q 'apt-get:.* update' "${d}/calls.log"
  test "$(cat "${d}/download_count")" = "2"
  test -f "${d}/cache/libmpv2_0.37.0-1_amd64.deb"
  echo "PASS: test_attempt1_timeout_falls_back_from_azure_mirror"
}

test_hard_ceiling_exceeded_fails_clearly() {
  local d out rc
  d="$(setup_case ceiling)"

  set +e
  out="$(run_case_env "$d" APT_LIBMPV2_MAX_SECONDS=0 "$TARGET" install "${d}/cache" 2>&1)"
  rc=$?
  set -e

  test "$rc" -ne 0
  printf '%s\n' "$out" | grep -q 'exceeded hard 0s ceiling'
  echo "PASS: test_hard_ceiling_exceeded_fails_clearly"
}

test_missing_libmpv_so_fails_clearly() {
  local d out rc
  d="$(setup_case missing_so)"

  set +e
  out="$(run_case_env "$d" FAKE_LDCONFIG_MISSING=1 "$TARGET" install "${d}/cache" 2>&1)"
  rc=$?
  set -e

  test "$rc" -ne 0
  printf '%s\n' "$out" | grep -q 'libmpv.so.2 was not found'
  echo "PASS: test_missing_libmpv_so_fails_clearly"
}

test_update_falls_back_from_azure_mirror() {
  local d
  d="$(setup_case update_fallback)"

  run_case_env "$d" FAKE_UPDATE_FAIL_ONCE=1 "$TARGET" update

  grep -q 'http://archive.ubuntu.com/ubuntu/' "${d}/etc/apt-mirrors.txt"
  test "$(cat "${d}/update_count")" = "2"
  echo "PASS: test_update_falls_back_from_azure_mirror"
}

test_cache_key_deterministic_across_mirrors() {
  local d out1 out2
  d="$(setup_case cache_key)"

  run_case_env "$d" FAKE_URI_MIRROR="http://azure.archive.ubuntu.com" GITHUB_OUTPUT="${d}/out1" "$TARGET" cache-key >/dev/null
  run_case_env "$d" FAKE_URI_MIRROR="http://archive.ubuntu.com" GITHUB_OUTPUT="${d}/out2" "$TARGET" cache-key >/dev/null
  out1="$(cat "${d}/out1")"
  out2="$(cat "${d}/out2")"
  test "$out1" = "$out2"
  printf '%s\n' "$out1" | grep -q '^key=libmpv2-apt-'
  printf '%s\n' "$out1" | grep -q '^restore-key=libmpv2-apt-'
  echo "PASS: test_cache_key_deterministic_across_mirrors"
}

test_cache_hit_and_install
test_attempt1_timeout_falls_back_from_azure_mirror
test_hard_ceiling_exceeded_fails_clearly
test_missing_libmpv_so_fails_clearly
test_update_falls_back_from_azure_mirror
test_cache_key_deterministic_across_mirrors
