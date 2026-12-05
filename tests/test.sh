#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

for script in docker/*.sh tests/*.sh; do
  bash -n "$script"
done
echo "ok - shell syntax"

bash tests/repository-contract-test.sh
bash tests/mailbox-run-test.sh
bash tests/config-test.sh
bash tests/folder-options-test.sh
bash tests/sync-job-state-test.sh
bash tests/notifications-test.sh
bash tests/compose-config-test.sh
