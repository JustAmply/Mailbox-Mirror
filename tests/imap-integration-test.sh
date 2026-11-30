#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
image="${1:-mailbox-mirror:smoke-test}"
fixture_image="mailbox-mirror:imap-fixture"
prefix="mailbox-mirror-imap-${RANDOM}-$$"
source_container="${prefix}-source"
destination_container="${prefix}-destination"
run_container="${prefix}-run"
checkpoint_volume="${prefix}-checkpoints"
run_options=()

if [[ -n "${MSYSTEM:-}" ]]; then
  export MSYS_NO_PATHCONV=1
fi

cleanup() {
  local result=$?
  if (( result != 0 )); then
    for container in "$run_container" "$source_container" "$destination_container"; do
      docker logs --tail 80 "$container" >&2 2>/dev/null || true
    done
  fi
  docker rm -f "$run_container" "$source_container" "$destination_container" >/dev/null 2>&1 || true
  docker volume rm "$checkpoint_volume" >/dev/null 2>&1 || true
  docker network rm "$prefix" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker info >/dev/null
docker image inspect "$image" >/dev/null
(cd "$repo_root" && docker build --tag "$fixture_image" tests/imap-fixtures)

# No exposed ports and no outbound network access during the test.
docker network create --internal "$prefix" >/dev/null
docker run --detach --name "$source_container" --network "$prefix" --network-alias source "$fixture_image" >/dev/null
docker run --detach --name "$destination_container" --network "$prefix" --network-alias destination "$fixture_image" >/dev/null
docker exec "$source_container" python3 /test/mailbox.py ready
docker exec "$destination_container" python3 /test/mailbox.py ready
docker exec "$source_container" python3 /test/mailbox.py seed

start_run() {
  docker run --detach --name "$run_container" --network "$prefix" \
    --env HOST1=source --env PORT1=143 --env USER1=fixture \
    --env PASSWORD1=FAKE-integration-password --env SSL1=false \
    --env HOST2=destination --env PORT2=143 --env USER2=fixture \
    --env PASSWORD2=FAKE-integration-password --env SSL2=false \
    --env "IMAPSYNC_EXTRA_ARGS=${1:-}" \
    "${run_options[@]}" --entrypoint /usr/local/bin/run-imapsync.sh "$image" >/dev/null
}

finish_run() {
  local expected_unchanged="${1:-}" expected_search_check="${2:-}"
  local exit_code
  exit_code="$(timeout 120 docker wait "$run_container")"
  if [[ "$exit_code" != "0" ]]; then
    echo "not ok - real IMAP mailbox run exited with ${exit_code}" >&2
    return 1
  fi
  if [[ -n "$expected_unchanged" ]]; then
    local output unchanged
    output="$(docker logs "$run_container")"
    unchanged="$(grep -c '^Folder unchanged:' <<< "$output" || true)"
    if [[ "$unchanged" != "$expected_unchanged" ]]; then
      echo "not ok - expected $expected_unchanged unchanged folders, got $unchanged" >&2
      return 1
    fi
    local search_checked=false
    if [[ "$output" == *"Checking SEARCH ALL works on both accounts."* ]]; then
      search_checked=true
    fi
    if [[ -n "$expected_search_check" && "$search_checked" != "$expected_search_check" ]]; then
      echo "not ok - SEARCH ALL compatibility check was $search_checked, expected $expected_search_check" >&2
      return 1
    fi
  fi
  docker rm "$run_container" >/dev/null
}

verify_mailboxes() {
  docker exec "$source_container" python3 /test/mailbox.py verify
}

# Emulate an installation's previous forced UID mode, then upgrade to the default.
start_run "--useuid"
finish_run
verify_mailboxes
start_run
finish_run
verify_mailboxes

# Keep checkpoints across adapter containers, as on a mounted state volume.
docker exec "$source_container" python3 /test/mailbox.py enable-modseq
docker exec "$destination_container" python3 /test/mailbox.py enable-modseq
run_options=(--mount "type=volume,source=${checkpoint_volume},target=/var/lib/imapsync")
start_run
finish_run 0 true
start_run
finish_run 3 false
echo "ok - unchanged folders skip message scans and the search compatibility check"

run_options+=(--env DRY_RUN=true)
start_run
finish_run 0
run_options=(--mount "type=volume,source=${checkpoint_volume},target=/var/lib/imapsync")

docker exec "$source_container" python3 /test/mailbox.py change-flags Projects project
start_run
finish_run 2 true
verify_mailboxes

start_run
finish_run 2
start_run
finish_run 3
docker exec "$destination_container" python3 /test/mailbox.py change-flags
start_run
finish_run 2
verify_mailboxes
echo "ok - flag changes on either server invalidate the folder checkpoint"
run_options=()

# Interrupt after at least one message arrived, while more are still pending.
# Abrupt process loss models a crash; lifecycle signal handling has separate tests.
docker exec "$source_container" python3 /test/mailbox.py seed-recovery
start_run "--maxbytespersecond 32768 --maxbytesafter 0"
docker exec "$destination_container" python3 /test/mailbox.py wait-partial
docker kill "$run_container" >/dev/null
[[ "$(docker wait "$run_container")" != "0" ]]
docker rm "$run_container" >/dev/null
start_run
finish_run
verify_mailboxes
echo "ok - real IMAP recovery after an interrupted transfer"

docker exec "$destination_container" python3 /test/mailbox.py replace-inbox-flags
start_run
finish_run
verify_mailboxes
echo "ok - bulk flag reconciliation restores distinct flag sets and clears removed flags"

docker exec "$destination_container" python3 /test/mailbox.py seed-destination-only
run_options=(--mount "type=volume,source=${checkpoint_volume},target=/var/lib/imapsync")
start_run
finish_run 2
start_run
finish_run 3
docker exec "$source_container" python3 /test/mailbox.py verify-additive
echo "ok - unchanged additive folders can contain destination-only mail"
run_options=(--env SYNC_MODE=mirror --env ALLOW_DELETIONS=true)
start_run
finish_run
verify_mailboxes
echo "ok - additive preserves and explicit mirror removes destination-only mail"

run_options=(
  --env USER2=routed
  --env $'FOLDER_INCLUDE=INBOX\nProjects\nProjects/Archive'
  --env 'FOLDER_EXCLUDE=Archive$'
  --env 'FOLDER_MAP=Projects=Mapped Projects'
  --env DESTINATION_PREFIX=Source/
)
start_run
finish_run
docker exec "$source_container" python3 /test/mailbox.py verify-routing
