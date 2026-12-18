#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/docker/config.sh"

fail() {
  echo "not ok - $*" >&2
  exit 1
}

assert_equal() {
  local expected="$1"
  local actual="$2"
  local message="$3"

  if [[ "$actual" != "$expected" ]]; then
    fail "${message}: expected '${expected}', got '${actual}'"
  fi
}

reset_env() {
  unset HOST1 USER1 PASSWORD1 HOST2 USER2 PASSWORD2 PASSWORD1_FILE PASSWORD2_FILE
  unset PORT1 PORT2 SSL1 SSL2 MAXAGE_DAYS DRY_RUN SYNC_FLAGS
  unset CRON_SCHEDULE RUN_ON_STARTUP MAX_LOG_SIZE_MB HEALTHCHECK_MAX_AGE_MINUTES
}

set_required_env() {
  HOST1=imap.source.test
  USER1=source@example.test
  PASSWORD1=source-password
  HOST2=imap.destination.test
  USER2=destination@example.test
  PASSWORD2=destination-password
}

assert_invalid() {
  local expected="$1"
  local output

  if output="$(mailbox_mirror_config_load 2>&1)"; then
    fail "configuration should be invalid"
  fi
  assert_equal "$expected" "$output" "configuration error"
}

test_defaults() {
  reset_env
  set_required_env

  mailbox_mirror_config_load

  assert_equal "*/5 * * * *" "$CRON_SCHEDULE" "cron default"
  assert_equal "true" "$RUN_ON_STARTUP" "startup default"
  assert_equal "false" "$DRY_RUN" "dry-run default"
  assert_equal "true" "$SSL1" "source TLS default"
  assert_equal "true" "$SSL2" "destination TLS default"
  assert_equal "true" "$SYNC_FLAGS" "sync flags default"
  assert_equal "10" "$MAX_LOG_SIZE_MB" "log size default"
}

test_missing_required_value() {
  reset_env
  set_required_env
  unset PASSWORD2
  assert_invalid "Missing required env var: PASSWORD2"
}

test_invalid_boolean() {
  reset_env
  set_required_env
  DRY_RUN=yes
  assert_invalid "Invalid boolean value for DRY_RUN: yes (expected true or false)"
  DRY_RUN=false
  SYNC_FLAGS=yes
  assert_invalid "Invalid boolean value for SYNC_FLAGS: yes (expected true or false)"
}

test_invalid_port() {
  reset_env
  set_required_env
  PORT1=65536
  assert_invalid "Invalid port value for PORT1: 65536 (expected 1 to 65535)"
}

test_invalid_maxage() {
  reset_env
  set_required_env
  MAXAGE_DAYS=0
  assert_invalid "Invalid integer value for MAXAGE_DAYS: 0 (expected a positive number)"
}

test_leading_zero_integer() {
  reset_env
  set_required_env
  MAX_LOG_SIZE_MB=08
  mailbox_mirror_config_load
  assert_equal "08" "$MAX_LOG_SIZE_MB" "leading-zero integer"
}

test_invalid_schedule() {
  reset_env
  set_required_env
  CRON_SCHEDULE="every minute"
  local output
  if output="$(mailbox_mirror_config_load 2>&1)"; then
    fail "invalid schedule should fail"
  fi
  assert_equal $'Invalid CRON_SCHEDULE: every minute\nExpected either a cron macro like @hourly or five cron fields.' "$output" "cron error"
}

test_cron_field_validation() {
  reset_env
  set_required_env
  local schedule
  for schedule in \
    '99 * * * *' '* 24 * * *' '* * 0 * *' '* * * 13 *' '* * * * 8' \
    '*/0 * * * *' '*/-1 * * * *' '*/2/3 * * * *' '5/2 * * * *' \
    '1, * * * *' ',1 * * * *' '1,,2 * * * *' '8-2 * * * *' \
    '* * * January *' '* * * * Funday' '999999999999999999999 * * * *' \
    '*/999999999999999999999 * * * *' '* * * * MON-FRI-SUN'; do
    CRON_SCHEDULE="$schedule"
    if mailbox_mirror_config_load >/dev/null 2>&1; then
      fail "invalid cron schedule accepted: ${schedule}"
    fi
  done

  for schedule in \
    '*/5 * * * *' '0,15,30,45 * * * *' '0-59/7 0-23/2 1-31/3 1-12 0-7' \
    '08 03 01 01 07' '0 9 * JAN-MAR MON-FRI' '0 9 * jan,jun mon,wed,fri' \
    '*/60 * * * *' '0-0 * * * *' '0000000001 * * * *' \
    '@reboot' '@yearly' '@annually' '@monthly' '@weekly' '@daily' '@midnight' '@hourly'; do
    CRON_SCHEDULE="$schedule"
    mailbox_mirror_config_load || fail "valid cron schedule rejected: ${schedule}"
  done
}

test_secret_configuration() {
  reset_env
  set_required_env
  PASSWORD1_FILE=/nonexistent/mailbox-mirror-secret
  assert_invalid "PASSWORD1_FILE must reference a readable, nonempty file"
  unset PASSWORD1_FILE
  export PASSWORD1='fake secret with spaces $ and quotes' UNRELATED_SECRET='not-for-cron'
  local snapshot
  snapshot="$(mailbox_mirror_config_snapshot)"
  [[ "$snapshot" != *UNRELATED_SECRET* ]] || fail "unrelated secrets copied into cron"
  unset PASSWORD1
  eval "$snapshot"
  assert_equal 'fake secret with spaces $ and quotes' "$PASSWORD1" 'snapshot escaping'
  unset UNRELATED_SECRET
}

test_runtime_limits() {
  reset_env
  set_required_env
  local option
  for option in HEALTHCHECK_MAX_RUN_MINUTES RUN_TIMEOUT_SECONDS SHUTDOWN_GRACE_SECONDS WEBHOOK_FAILURE_THRESHOLD; do
    printf -v "$option" '%s' 0
    if mailbox_mirror_config_load >/dev/null 2>&1; then fail "zero accepted for $option"; fi
    unset "$option"
  done
  LOCK_WAIT_SECONDS=-1
  if mailbox_mirror_config_load >/dev/null 2>&1; then fail "negative lock wait accepted"; fi
  LOCK_WAIT_SECONDS=0
  mailbox_mirror_config_load
  unset LOCK_WAIT_SECONDS
  WEBHOOK_URL=file:///etc/passwd
  if mailbox_mirror_config_load >/dev/null 2>&1; then fail "non-HTTP webhook accepted"; fi
  unset WEBHOOK_URL
}

test_runtime_limits
test_secret_configuration
test_defaults
test_missing_required_value
test_invalid_boolean
test_invalid_port
test_invalid_maxage
test_leading_zero_integer
test_invalid_schedule
test_cron_field_validation

echo "ok - runtime configuration contract"
