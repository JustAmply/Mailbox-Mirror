#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

if ! git check-ignore --quiet .env || ! git check-ignore --quiet .env.local; then
  echo "not ok - ignore local mailbox credential files" >&2
  exit 1
fi

while IFS= read -r -d '' file; do
  case "$file" in
    .env.example|.env.multi-mailbox.example) ;;
    *) echo "not ok - a local environment file is tracked: $file" >&2; exit 1 ;;
  esac
done < <(git ls-files -z -- ':(glob)**/.env' ':(glob)**/.env.*')

awk -v placeholder="'replace-me'" '
  /^(MAILBOX_[ABC]_)?PASSWORD[12]=/ && $0 !~ ("=" placeholder "$") {
    print FILENAME ":" FNR ": use the example password placeholder" > "/dev/stderr"
    failed = 1
  }
  END { exit failed }
' .env.example .env.multi-mailbox.example
echo "ok - local credentials ignored and examples use placeholders"

shopt -s nullglob
awk '
  /^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]+/ {
    sub(/^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]+/, "")
    ref = $1
    gsub(/["\047]/, "", ref)
    if (ref !~ /^(\.\/|docker:\/\/)/ && ref !~ /^[^@]+@v[0-9]+$/) {
      print FILENAME ":" FNR ": pin the GitHub Action to its upstream major tag" > "/dev/stderr"
      failed = 1
    }
  }
  END { exit failed }
' .github/workflows/*.yml .github/workflows/*.yaml
echo "ok - GitHub Actions use upstream major-version tags"
