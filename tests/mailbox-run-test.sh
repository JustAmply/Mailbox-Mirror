#!/usr/bin/env bash
set -euo pipefail

fixture_dir="$(mktemp -d)"
trap 'rm -rf "$fixture_dir"' EXIT

SYNC_JOB_STATE_DIR="${fixture_dir}/state"
SYNC_JOB_STATE_CRON_PID_FILE="${fixture_dir}/run/cron.pid"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

source "${repo_root}/docker/mailbox-run.sh"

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

reset_run() {
  rm -rf "$SYNC_JOB_STATE_DIR"
  rm -f "${fixture_dir}/imapsync.args" "${fixture_dir}/run.log"
  unset HOST1 USER1 PASSWORD1 HOST2 USER2 PASSWORD2 PASSWORD1_FILE PASSWORD2_FILE
  unset PORT1 PORT2 SSL1 SSL2 AUTHMECH1 AUTHMECH2 FOLDER_FILTER FOLDER_INCLUDE MAXAGE_DAYS SYNC_FLAGS
  unset SYNC_MODE ALLOW_DELETIONS FOLDER_EXCLUDE FOLDER_MAP DESTINATION_PREFIX
  unset DRY_RUN IMAPSYNC_EXTRA_ARGS CRON_SCHEDULE RUN_ON_STARTUP MAX_LOG_SIZE_MB
  unset HEALTHCHECK_MAX_AGE_MINUTES FAKE_IMAPSYNC_OUTPUT PERL5LIB FAKE_IMAP_CASE FAKE_IMAP_CONNECT_FAIL
  HOST1=imap.source.test
  USER1=source@example.test
  PASSWORD1=source-password
  HOST2=imap.destination.test
  USER2=destination@example.test
  PASSWORD2=destination-password
  LOCK_FILE="${fixture_dir}/locks/mailbox-run.lock"
  FAKE_FLOCK_EXIT=0
  FAKE_IMAPSYNC_EXIT=0
  export HOST1 USER1 PASSWORD1 HOST2 USER2 PASSWORD2 LOCK_FILE
  export FAKE_FLOCK_EXIT FAKE_IMAPSYNC_EXIT
}

mkdir -p "${fixture_dir}/bin"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'while (( $# )); do' \
  '  case "$1" in' \
  '    --passfile1|--passfile2) flag="$1"; shift; [[ -r "$1" ]] || exit 90; printf "%s\n%s\n" "$flag" "$(cat "$1")" ;;' \
  '    *) printf "%s\n" "$1" ;;' \
  '  esac; shift' \
  'done > "$FAKE_IMAPSYNC_ARGS"' \
  'if [[ -n "${FAKE_IMAPSYNC_OUTPUT:-}" ]]; then printf "%s\n" "$FAKE_IMAPSYNC_OUTPUT"; fi' \
  'exit "${FAKE_IMAPSYNC_EXIT:-0}"' \
  > "${fixture_dir}/bin/imapsync"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  '[[ "${*: -1}" == 10 ]] && exit 0' \
  'exit "${FAKE_FLOCK_EXIT:-0}"' \
  > "${fixture_dir}/bin/flock"
printf '%s\n' '#!/usr/bin/env bash' 'exec "$@"' > "${fixture_dir}/bin/setsid"
chmod +x "${fixture_dir}/bin/setsid"
chmod +x "${fixture_dir}/bin/imapsync" "${fixture_dir}/bin/flock"
export PATH="${fixture_dir}/bin:${PATH}"
export FAKE_IMAPSYNC_ARGS="${fixture_dir}/imapsync.args"

test_successful_mailbox_run() {
  reset_run

  mailbox_run_execute > "${fixture_dir}/run.log"

  assert_equal "success" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "successful status"
  [[ "$(<"${SYNC_JOB_STATE_DIR}/last_success_at")" =~ ^[0-9]+$ ]] \
    || fail "successful run should record its completion time"
  local expected_args
  expected_args=$'--host1\nimap.source.test\n--user1\nsource@example.test\n--passfile1\nsource-password\n--host2\nimap.destination.test\n--user2\ndestination@example.test\n--passfile2\ndestination-password\n--automap\n--syncinternaldates\n--nofoldersizes\n--noreleasecheck\n--ssl1\n--ssl2'
  assert_equal "$expected_args" "$(<"$FAKE_IMAPSYNC_ARGS")" "minimal adapter arguments"
  grep -Fq "imapsync finished successfully." "${fixture_dir}/run.log" \
    || fail "successful run should be logged"
}

test_optional_configuration_reaches_adapter() {
  reset_run
  PORT1=1143
  PORT2=2993
  SSL1=false
  AUTHMECH1=LOGIN
  AUTHMECH2=XOAUTH2
  FOLDER_FILTER=INBOX
  MAXAGE_DAYS=30
  DRY_RUN=true
  IMAPSYNC_EXTRA_ARGS="--delete2 --expunge2 --releasecheck"
  export PORT1 PORT2 SSL1 AUTHMECH1 AUTHMECH2 FOLDER_FILTER MAXAGE_DAYS DRY_RUN IMAPSYNC_EXTRA_ARGS

  mailbox_run_execute > "${fixture_dir}/run.log"

  local expected_args
  expected_args=$'--host1\nimap.source.test\n--user1\nsource@example.test\n--passfile1\nsource-password\n--host2\nimap.destination.test\n--user2\ndestination@example.test\n--passfile2\ndestination-password\n--automap\n--syncinternaldates\n--nofoldersizes\n--noreleasecheck\n--port1\n1143\n--port2\n2993\n--ssl2\n--authmech1\nLOGIN\n--authmech2\nXOAUTH2\n--include\n(?i)^INBOX$\n--maxage\n30\n--dry\n--delete2\n--expunge2\n--releasecheck'
  assert_equal "$expected_args" "$(<"$FAKE_IMAPSYNC_ARGS")" "optional adapter arguments"
  [[ "$(<"${SYNC_JOB_STATE_DIR}/last_status")" == dry_run ]] || fail "dry run status missing"
  [[ ! -f "${SYNC_JOB_STATE_DIR}/last_success_at" ]] || fail "dry run recorded real success"
  grep -Fq "Starting imapsync in dry-run mode..." "${fixture_dir}/run.log" \
    || fail "dry run should be logged"
}

test_invalid_configuration_fails_run() {
  reset_run
  unset PASSWORD2

  local output
  if output="$(mailbox_run_execute 2>&1)"; then
    fail "invalid configuration should fail the mailbox run"
  fi

  assert_equal "Missing required env var: PASSWORD2" "$output" "configuration error"
  assert_equal "failure" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "invalid configuration status"
  [[ ! -e "$FAKE_IMAPSYNC_ARGS" ]] || fail "adapter should not run with invalid configuration"
}

test_active_lock_skips_adapter() {
  reset_run
  FAKE_FLOCK_EXIT=1
  export FAKE_FLOCK_EXIT

  mailbox_run_execute > "${fixture_dir}/run.log"

  assert_equal "skipped" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "locked status"
  [[ ! -e "$FAKE_IMAPSYNC_ARGS" ]] || fail "adapter should not run while lock is active"
  grep -Fq "Previous mailbox run still active" "${fixture_dir}/run.log" \
    || fail "skipped run should be logged"
}

test_adapter_failure_fails_run() {
  reset_run
  FAKE_IMAPSYNC_EXIT=23
  export FAKE_IMAPSYNC_EXIT

  local adapter_exit
  if mailbox_run_execute > "${fixture_dir}/run.log"; then
    fail "adapter failure should fail the mailbox run"
  else
    adapter_exit=$?
  fi

  assert_equal "23" "$adapter_exit" "adapter exit code"
  assert_equal "failure" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "adapter failure status"
}

test_password_files() {
  reset_run
  PASSWORD1_FILE="${fixture_dir}/source-secret"
  PASSWORD2_FILE="${fixture_dir}/destination-secret"
  printf '%s\n' 'file-source-fake' > "$PASSWORD1_FILE"
  printf '%s\n' 'file-destination-fake' > "$PASSWORD2_FILE"
  export PASSWORD1_FILE PASSWORD2_FILE
  unset PASSWORD1 PASSWORD2
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq 'file-source-fake' "$FAKE_IMAPSYNC_ARGS" || fail "source secret not loaded"
  grep -Fxq 'file-destination-fake' "$FAKE_IMAPSYNC_ARGS" || fail "destination secret not loaded"
  [[ -f "$PASSWORD1_FILE" && -f "$PASSWORD2_FILE" ]] || fail "external secrets must not be deleted"
}

test_legacy_dry_argument() {
  reset_run
  IMAPSYNC_EXTRA_ARGS=--dry
  mailbox_run_execute > "${fixture_dir}/run.log"
  assert_equal dry_run "$(<"${SYNC_JOB_STATE_DIR}/last_status")" 'legacy dry run'
  [[ ! -f "${SYNC_JOB_STATE_DIR}/last_success_at" ]] || fail 'legacy dry run recorded success'
}

test_inbox_and_non_inbox_folder_filter_args() {
  reset_run
  FOLDER_FILTER=Inbox
  export FOLDER_FILTER
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq '(?i)^INBOX$' "$FAKE_IMAPSYNC_ARGS" || fail "Inbox should emit case-insensitive include"

  reset_run
  FOLDER_FILTER='Sent Items'
  export FOLDER_FILTER
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq 'Sent Items' "$FAKE_IMAPSYNC_ARGS" || fail "non-INBOX folder should use --folder"
  ! grep -Fxq '(?i)^INBOX$' "$FAKE_IMAPSYNC_ARGS" || fail "non-INBOX folder must not add INBOX include"

  reset_run
  FOLDER_FILTER=INBOX
  FOLDER_INCLUDE=Inbox
  export FOLDER_FILTER FOLDER_INCLUDE
  mailbox_run_execute > "${fixture_dir}/run.log"
  assert_equal "1" "$(grep -Fxc '(?i)^INBOX$' "$FAKE_IMAPSYNC_ARGS")" "deduplicated INBOX include"
}

test_ignored_folder_filter_fails_run() {
  reset_run
  FOLDER_FILTER=sent
  FAKE_IMAPSYNC_OUTPUT=$'Host1: folders list (first the raw imap format then the [X] = [Y]):\n[Archive]\n[Inbox]\n[Sent]\n\nHost2: folders list (first the raw imap format then the [X] = [Y]):\n[INBOX]\n\nHost1: warning! ignoring folder sent because it is not in host1 whole folders list.\nFolders synced                          : 0/0 synced'
  export FOLDER_FILTER FAKE_IMAPSYNC_OUTPUT

  local output="" run_exit=0
  if output="$(mailbox_run_execute 2>&1)"; then
    fail "ignored FOLDER_FILTER should fail the mailbox run"
  else
    run_exit=$?
  fi

  assert_equal "1" "$run_exit" "ignored folder filter exit code"
  assert_equal "failure" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "ignored folder filter status"
  assert_equal "1" "$(<"${SYNC_JOB_STATE_DIR}/last_exit_code")" "ignored folder filter recorded exit code"
  grep -Fq "Selected source folder not found on host1: 'sent' (did you mean 'Sent'?). Available folders: Archive, Inbox, Sent" <<< "$output" \
    || fail "ignored folder filter error should suggest case match and available folders"
  assert_equal "Selected source folder not found on host1: 'sent' (did you mean 'Sent'?). Available folders: Archive, Inbox, Sent" \
    "$(<"${SYNC_JOB_STATE_DIR}/last_error")" "recorded last_error"

  local health_output=""
  sync_job_state_record_cron_started "$$"
  if health_output="$(sync_job_state_check_health 2>&1)"; then
    fail "healthcheck should fail after folder error"
  fi
  grep -Fq "did you mean 'Sent'?" <<< "$health_output" || fail "healthcheck output missing suggestion"

  local status_json
  status_json="$(SYNC_JOB_STATE_DIR="$SYNC_JOB_STATE_DIR" bash "${repo_root}/docker/status.sh")"
  grep -Fq '"last_error" : "Selected source folder not found on host1:' <<< "$status_json" \
    || fail "status JSON missing last_error"
}

test_unmatched_inbox_include_fails_run() {
  reset_run
  FOLDER_FILTER=INBOX
  FAKE_IMAPSYNC_OUTPUT=$'Host1: folders list (first the raw imap format then the [X] = [Y]):\n[Archive]\n\nHost2: folders list (first the raw imap format then the [X] = [Y]):\n[INBOX]\n\nIncluding folders matching pattern (?i)^INBOX$\n\nFolders synced                          : 0/0 synced'
  export FOLDER_FILTER FAKE_IMAPSYNC_OUTPUT

  local output="" run_exit=0
  if output="$(mailbox_run_execute 2>&1)"; then
    fail "unmatched INBOX include should fail the mailbox run"
  else
    run_exit=$?
  fi

  assert_equal "1" "$run_exit" "unmatched INBOX include exit code"
  assert_equal "failure" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "unmatched INBOX include status"
  grep -Fq "Selected source folder not found on host1: 'INBOX'. Available folders: Archive" <<< "$output" \
    || fail "unmatched INBOX include error should list available folders"
}

test_partially_ignored_folder_include_fails_run() {
  reset_run
  FOLDER_INCLUDE=$'Inbox\nMissing'
  FAKE_IMAPSYNC_OUTPUT=$'Host1: warning! ignoring folder Missing because it is not in host1 whole folders list.\nFolders synced                          : 1/1 synced'
  export FOLDER_INCLUDE FAKE_IMAPSYNC_OUTPUT

  local run_exit=0
  if mailbox_run_execute > "${fixture_dir}/run.log" 2>&1; then
    fail "partially ignored FOLDER_INCLUDE should fail the mailbox run"
  else
    run_exit=$?
  fi

  assert_equal "1" "$run_exit" "partially ignored folder include exit code"
  assert_equal "failure" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "partially ignored folder include status"
}

test_zero_synced_folders_with_filter_fails_run() {
  reset_run
  FOLDER_FILTER=Inbox
  FAKE_IMAPSYNC_OUTPUT='Folders synced                          : 0/0 synced'
  export FOLDER_FILTER FAKE_IMAPSYNC_OUTPUT

  local run_exit=0
  if mailbox_run_execute > "${fixture_dir}/run.log" 2>&1; then
    fail "zero synced folders with FOLDER_FILTER should fail the mailbox run"
  else
    run_exit=$?
  fi

  assert_equal "1" "$run_exit" "zero synced folders exit code"
  assert_equal "failure" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "zero synced folders status"
}

test_dry_run_with_missing_folder_fails_run() {
  reset_run
  DRY_RUN=true
  FOLDER_FILTER=Missing
  FAKE_IMAPSYNC_OUTPUT=$'Host1: warning! ignoring folder Missing because it is not in host1 whole folders list.\nFolders synced                          : 0/0 synced'
  export DRY_RUN FOLDER_FILTER FAKE_IMAPSYNC_OUTPUT

  local run_exit=0
  if mailbox_run_execute > "${fixture_dir}/run.log" 2>&1; then
    fail "dry run with missing folder should fail the mailbox run"
  else
    run_exit=$?
  fi

  assert_equal "1" "$run_exit" "dry run missing folder exit code"
  assert_equal "failure" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "dry run missing folder status"
  [[ ! -e "${SYNC_JOB_STATE_DIR}/last_dry_run_at" ]] || fail "failed dry run recorded dry_run_at"
}

test_adapter_symbolic_error_and_recovery_clears_last_error() {
  reset_run
  FAKE_IMAPSYNC_EXIT=161
  FAKE_IMAPSYNC_OUTPUT='Exiting with return value 161 (EXIT_AUTHENTICATION_FAILURE_USER1) 1/50 nb_errors/max_errors PID 123'
  export FAKE_IMAPSYNC_EXIT FAKE_IMAPSYNC_OUTPUT

  if mailbox_run_execute > "${fixture_dir}/run.log" 2>&1; then
    fail "adapter auth failure should fail"
  fi
  assert_equal "imapsync exited with code 161 (EXIT_AUTHENTICATION_FAILURE_USER1)" \
    "$(<"${SYNC_JOB_STATE_DIR}/last_error")" "symbolic adapter error recorded"

  FAKE_IMAPSYNC_EXIT=0
  FAKE_IMAPSYNC_OUTPUT='Folders synced                          : 1/1 synced'
  mailbox_run_execute > "${fixture_dir}/run.log" 2>&1
  [[ ! -e "${SYNC_JOB_STATE_DIR}/last_error" ]] || fail "successful run should clear last_error"
}

test_matching_folder_filter_succeeds() {
  reset_run
  FOLDER_FILTER=Inbox
  FAKE_IMAPSYNC_OUTPUT=$'Including folders matching pattern (?i)^INBOX$\n[Inbox]\n\nFolders synced                          : 1/1 synced\nMessages transferred                    : 2'
  export FOLDER_FILTER FAKE_IMAPSYNC_OUTPUT

  mailbox_run_execute > "${fixture_dir}/run.log"

  assert_equal "success" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "matching folder filter status"
  assert_equal "2" "$(<"${SYNC_JOB_STATE_DIR}/last_messages_transferred")" "matching folder filter transferred count"
}

test_zero_synced_folders_without_filter_succeeds() {
  reset_run
  FAKE_IMAPSYNC_OUTPUT='Folders synced                          : 0/0 synced'
  export FAKE_IMAPSYNC_OUTPUT

  mailbox_run_execute > "${fixture_dir}/run.log"

  assert_equal "success" "$(<"${SYNC_JOB_STATE_DIR}/last_status")" "unfiltered zero folders status"
}

test_provider_message_id_matching_and_override() {
  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  export HOST1 HOST2
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq -- '--useheader' "$FAKE_IMAPSYNC_ARGS" || fail "Yahoo/Gmail should enable --useheader"
  grep -Fxq -- 'Message-Id' "$FAKE_IMAPSYNC_ARGS" || fail "Yahoo/Gmail should match on Message-Id"

  reset_run
  HOST1=imap.mail.yahoo.co.jp
  HOST2=imap.example.test
  export HOST1 HOST2
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq -- 'Message-Id' "$FAKE_IMAPSYNC_ARGS" || fail "Yahoo host1 should enable Message-Id matching"

  reset_run
  HOST1=imap.source.test
  HOST2=imap.gmail.com
  export HOST1 HOST2
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq -- 'Message-Id' "$FAKE_IMAPSYNC_ARGS" || fail "Gmail host2 should enable Message-Id matching"

  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  IMAPSYNC_EXTRA_ARGS='--useheader Received'
  export HOST1 HOST2 IMAPSYNC_EXTRA_ARGS
  mailbox_run_execute > "${fixture_dir}/run.log"
  ! grep -Fxq -- 'Message-Id' "$FAKE_IMAPSYNC_ARGS" || fail "explicit --useheader override should suppress automatic Message-Id"

  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  IMAPSYNC_EXTRA_ARGS='--nouseheader'
  export HOST1 HOST2 IMAPSYNC_EXTRA_ARGS
  mailbox_run_execute > "${fixture_dir}/run.log"
  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  IMAPSYNC_EXTRA_ARGS='--nouseheader'
  export HOST1 HOST2 IMAPSYNC_EXTRA_ARGS
  mailbox_run_execute > "${fixture_dir}/run.log"
  ! grep -Fxq -- '--useheader' "$FAKE_IMAPSYNC_ARGS" || fail "explicit --nouseheader should suppress automatic --useheader"

  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  SYNC_FLAGS=false
  export HOST1 HOST2 SYNC_FLAGS
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq -- '--noresyncflags' "$FAKE_IMAPSYNC_ARGS" || fail "SYNC_FLAGS=false should pass --noresyncflags"
  grep -Fxq -- 'Message-Id' "$FAKE_IMAPSYNC_ARGS" || fail "Yahoo/Gmail with SYNC_FLAGS=false should still pass Message-Id"
}

test_gmail_archive_deduplication_search1() {
  mkdir -p "${fixture_dir}/perl5/Mail"
  cat > "${fixture_dir}/perl5/Mail/IMAPClient.pm" <<'EOF'
package Mail::IMAPClient;
use strict;
use warnings;

sub new {
    my ($class, %args) = @_;
    if ($ENV{FAKE_IMAP_CONNECT_FAIL}) {
        $@ = "simulated IMAP failure";
        return undef;
    }
    return bless { server => $args{Server}, folder => '' }, $class;
}
sub list {
    my ($self) = @_;
    if ($self->{server} =~ /yahoo/) {
        return ('* LIST (\HasNoChildren) "/" "Inbox"' . "\r\n");
    }
    return (
        '* LIST (\HasNoChildren) "/" "INBOX"' . "\r\n",
        '* LIST (\All \HasNoChildren) "/" "[Gmail]/Alle Nachrichten"' . "\r\n",
        '* LIST (\HasNoChildren \Trash) "/" "[Gmail]/Papierkorb"' . "\r\n",
        '* LIST (\HasNoChildren \Junk) "/" "[Gmail]/Spam"' . "\r\n",
    );
}
sub examine {
    my ($self, $folder) = @_;
    $self->{folder} = $folder;
    return 1;
}
sub sentsince {
    my ($self) = @_;
    return (101, 104) if ($ENV{FAKE_IMAP_CASE} // '') eq 'all_archived';
    return (101, 102, 103, 104, 105, 106);
}
sub messages { return shift->sentsince(@_); }
sub search {
    my ($self, $query) = @_;
    $@ = '';
    my %map;
    if ($self->{folder} eq '[Gmail]/Alle Nachrichten') {
        %map = (201 => '<archived@ex>', 203 => '<in-inbox@ex>');
    } elsif ($self->{folder} eq '[Gmail]/Papierkorb') {
        %map = (301 => '<trashed@ex>');
    } elsif ($self->{folder} eq 'INBOX') {
        %map = (401 => '<in-inbox@ex>');
    }
    my @hits;
    for my $uid (sort { $a <=> $b } keys %map) {
        my $mid = $map{$uid};
        push @hits, $uid if index(lc($query), lc($mid)) >= 0;
    }
    return @hits;
}
sub parse_headers {
    my ($self, $uids) = @_;
    my %data = (
        101 => { 'Message-Id' => ['<ARCHIVED@ex>'] },
        102 => { 'Message-Id' => ['<new1@ex>'] },
        103 => { 'Message-Id' => ['<in-inbox@ex>'] },
        104 => { 'Message-Id' => ['<trashed@ex>'] },
        105 => { 'Message-Id' => ['<new2@ex>'] },
        106 => {},
        201 => { 'Message-Id' => ['<archived@ex>'] },
        203 => { 'Message-Id' => ['<in-inbox@ex>'] },
        301 => { 'Message-Id' => ['<trashed@ex>'] },
        401 => { 'Message-Id' => ['<in-inbox@ex>'] },
    );
    my %out;
    for my $uid (@{$uids}) {
        $out{$uid} = $data{$uid} || {};
    }
    return \%out;
}
sub logout { return 1; }
1;
EOF

  perl -I"${fixture_dir}/perl5" -c "${repo_root}/docker/gmail-search1.pl" >/dev/null 2>&1 \
    || fail "gmail-search1.pl syntax check failed"

  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  FOLDER_FILTER=INBOX
  MAXAGE_DAYS=7
  SYNC_FLAGS=false
  PERL5LIB="${fixture_dir}/perl5"
  export HOST1 HOST2 FOLDER_FILTER MAXAGE_DAYS SYNC_FLAGS PERL5LIB
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq -- 'UID 102,105:106' "$FAKE_IMAPSYNC_ARGS" \
    || fail "SYNC_FLAGS=false should filter archived/trashed/in-inbox UIDs via --search1"

  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  FOLDER_FILTER=INBOX
  MAXAGE_DAYS=7
  SYNC_FLAGS=true
  PERL5LIB="${fixture_dir}/perl5"
  export HOST1 HOST2 FOLDER_FILTER MAXAGE_DAYS SYNC_FLAGS PERL5LIB
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq -- 'UID 102:103,105:106' "$FAKE_IMAPSYNC_ARGS" \
    || fail "SYNC_FLAGS=true should keep INBOX UIDs for flag resync while skipping archived/trashed"

  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  FOLDER_FILTER=INBOX
  SYNC_FLAGS=false
  FAKE_IMAP_CASE=all_archived
  PERL5LIB="${fixture_dir}/perl5"
  export HOST1 HOST2 FOLDER_FILTER SYNC_FLAGS FAKE_IMAP_CASE PERL5LIB
  mailbox_run_execute > "${fixture_dir}/run.log"
  grep -Fxq -- 'BEFORE 01-Jan-1970' "$FAKE_IMAPSYNC_ARGS" \
    || fail "all-archived mailbox should pass BEFORE 01-Jan-1970"

  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  FOLDER_FILTER=INBOX
  SYNC_MODE=mirror
  ALLOW_DELETIONS=true
  PERL5LIB="${fixture_dir}/perl5"
  export HOST1 HOST2 FOLDER_FILTER SYNC_MODE ALLOW_DELETIONS PERL5LIB
  mailbox_run_execute > "${fixture_dir}/run.log"
  ! grep -Fxq -- '--search1' "$FAKE_IMAPSYNC_ARGS" \
    || fail "mirror mode must not skip archived host1 messages"

  reset_run
  HOST1=imap.mail.yahoo.com
  HOST2=imap.gmail.com
  FOLDER_FILTER=INBOX
  FAKE_IMAP_CONNECT_FAIL=1
  PERL5LIB="${fixture_dir}/perl5"
  export HOST1 HOST2 FOLDER_FILTER FAKE_IMAP_CONNECT_FAIL PERL5LIB
  mailbox_run_execute > "${fixture_dir}/run.log" 2>&1
  ! grep -Fxq -- '--search1' "$FAKE_IMAPSYNC_ARGS" \
    || fail "failed pre-check should fall back without --search1"
  grep -Fq "Gmail archive deduplication pre-check failed" "${fixture_dir}/run.log" \
    || fail "failed pre-check should log warning"
}

test_legacy_dry_argument
test_password_files
test_successful_mailbox_run
test_optional_configuration_reaches_adapter
test_invalid_configuration_fails_run
test_active_lock_skips_adapter
test_adapter_failure_fails_run
test_inbox_and_non_inbox_folder_filter_args
test_ignored_folder_filter_fails_run
test_unmatched_inbox_include_fails_run
test_partially_ignored_folder_include_fails_run
test_zero_synced_folders_with_filter_fails_run
test_dry_run_with_missing_folder_fails_run
test_adapter_symbolic_error_and_recovery_clears_last_error
test_matching_folder_filter_succeeds
test_zero_synced_folders_without_filter_succeeds
test_provider_message_id_matching_and_override
test_gmail_archive_deduplication_search1

echo "ok - mailbox run contract"
