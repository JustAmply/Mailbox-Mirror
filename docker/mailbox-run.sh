#!/usr/bin/env bash

mailbox_run_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_mailbox_run_lib_dir="$mailbox_run_lib_dir"
source "${mailbox_run_lib_dir}/config.sh"
source "${mailbox_run_lib_dir}/sync-job-state.sh"
unset mailbox_run_lib_dir

_mailbox_run_log() {
  if declare -F log >/dev/null; then
    log "$*"
  else
    echo "$*"
  fi
}

_mailbox_run_is_gmail_host() {
  local host="${1,,}"
  host="${host%.}"
  [[ "$host" =~ (^|\.)(gmail\.com|googlemail\.com)$ ]]
}

_mailbox_run_is_message_id_host() {
  local host="${1,,}"
  host="${host%.}"
  [[ "$host" =~ (^|\.)(yahoo\.[a-z0-9.-]+|yahoodns\.net)$ ]] || _mailbox_run_is_gmail_host "$host"
}

_mailbox_run_selects_only_inbox() {
  local line include_count=0

  [[ -z "${FOLDER_EXCLUDE:-}" && -z "${FOLDER_MAP:-}" && -z "${DESTINATION_PREFIX:-}" ]] || return 1

  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    [[ "${line^^}" == "INBOX" ]] || return 1
    include_count=$((include_count + 1))
  done <<< "${FOLDER_INCLUDE:-}"

  if [[ -n "${FOLDER_FILTER:-}" ]]; then
    [[ "${FOLDER_FILTER^^}" == "INBOX" ]] || return 1
    return 0
  fi

  (( include_count > 0 ))
}

_mailbox_run_compute_gmail_search1() {
  local arg
  local -a extra_args=()

  [[ "${SYNC_MODE:-additive}" == "additive" ]] || return 0
  _mailbox_run_selects_only_inbox || return 0
  _mailbox_run_is_gmail_host "${HOST2:-}" || return 0

  if [[ -n "${IMAPSYNC_EXTRA_ARGS:-}" ]]; then
    read -r -a extra_args <<< "${IMAPSYNC_EXTRA_ARGS}"
    for arg in "${extra_args[@]}"; do
      case "$arg" in
        --search|--search=*|--search1|--search1=*) return 0 ;;
      esac
    done
  fi

  perl "${_mailbox_run_lib_dir}/gmail-search1.pl" "$mailbox_password_file1" "$mailbox_password_file2"
}

_mailbox_run_uses_message_id_header_matching() {
  local arg
  local -a extra_args=()

  if ! _mailbox_run_is_message_id_host "${HOST1:-}" && ! _mailbox_run_is_message_id_host "${HOST2:-}"; then
    return 1
  fi

  if [[ -n "${IMAPSYNC_EXTRA_ARGS:-}" ]]; then
    read -r -a extra_args <<< "${IMAPSYNC_EXTRA_ARGS}"
    for arg in "${extra_args[@]}"; do
      case "$arg" in
        --useheader|--useheader=*|--nouseheader) return 1 ;;
      esac
    done
  fi

  return 0
}

_mailbox_run_build_command() {
  local -n mailbox_run_command_ref="$1"
  mailbox_run_command_ref=(
    imapsync
    --host1 "$HOST1"
    --user1 "$USER1"
    --passfile1 "$mailbox_password_file1"
    --host2 "$HOST2"
    --user2 "$USER2"
    --passfile2 "$mailbox_password_file2"
    --automap
    --syncinternaldates
    --nofoldersizes
    --noreleasecheck
  )

  if [[ -n "${PORT1:-}" ]]; then mailbox_run_command_ref+=(--port1 "$PORT1"); fi
  if [[ -n "${PORT2:-}" ]]; then mailbox_run_command_ref+=(--port2 "$PORT2"); fi
  if [[ "${SSL1:-true}" == "true" ]]; then mailbox_run_command_ref+=(--ssl1); fi
  if [[ "${SSL2:-true}" == "true" ]]; then mailbox_run_command_ref+=(--ssl2); fi
  if [[ -n "${AUTHMECH1:-}" ]]; then mailbox_run_command_ref+=(--authmech1 "$AUTHMECH1"); fi
  if [[ -n "${AUTHMECH2:-}" ]]; then mailbox_run_command_ref+=(--authmech2 "$AUTHMECH2"); fi
  if [[ -n "${FOLDER_FILTER:-}" ]]; then mailbox_folder_options_append_source_folder "$1" "$FOLDER_FILTER"; fi
  if [[ -n "${MAXAGE_DAYS:-}" ]]; then mailbox_run_command_ref+=(--maxage "$MAXAGE_DAYS"); fi
  if sync_job_state_is_dry_run; then mailbox_run_command_ref+=(--dry); fi
  mailbox_folder_options_append "$1"
  if _mailbox_run_uses_message_id_header_matching; then
    mailbox_run_command_ref+=(--useheader Message-Id)
  fi
  local gmail_search1=""
  if gmail_search1="$(_mailbox_run_compute_gmail_search1)"; then
    if [[ -n "$gmail_search1" ]]; then
      mailbox_run_command_ref+=(--search1 "$gmail_search1")
    fi
  else
    _mailbox_run_log "Gmail archive deduplication pre-check failed; continuing with standard sync." >&2
  fi
  if [[ -n "${IMAPSYNC_EXTRA_ARGS:-}" ]]; then
    local extra_args
    read -r -a extra_args <<< "${IMAPSYNC_EXTRA_ARGS}"
    mailbox_run_command_ref+=("${extra_args[@]}")
  fi
}

_mailbox_run_has_explicit_folder_selection() {
  local line
  if [[ -n "${FOLDER_FILTER:-}" ]]; then
    return 0
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] && return 0
  done <<< "${FOLDER_INCLUDE:-}"
  return 1
}

_mailbox_run_diagnose_selected_folders() {
  local output_file="$1"

  if ! _mailbox_run_has_explicit_folder_selection || [[ ! -f "$output_file" ]]; then
    return 0
  fi

  perl -e '
    use strict;
    use warnings;

    my ($path) = @ARGV;
    open my $fh, "<", $path or exit 0;

    my @missing;
    my %seen_missing;
    my @available;
    my %seen_available;
    my $in_host1_folders = 0;
    my $saw_inbox_include = 0;
    my $folders_synced = "";

    while (my $line = <$fh>) {
      $line =~ s/\r?\n$//;

      if ($saw_inbox_include) {
        $saw_inbox_include = 0;
        if ($line !~ /^\[/ && !$seen_missing{"INBOX"}++) {
          push @missing, "INBOX";
        }
      }

      if ($line =~ /^Host1: warning! ignoring folder (.+) because it is not in host1 whole folders list\.$/) {
        my $folder = $1;
        push @missing, $folder unless $seen_missing{$folder}++;
      } elsif ($line =~ /^Including folders matching pattern \(\?i\)\^INBOX\$$/) {
        $saw_inbox_include = 1;
      } elsif ($line =~ /^Host1: folders list\b/) {
        $in_host1_folders = 1;
      } elsif ($in_host1_folders) {
        if ($line =~ /^(?:Host2: folders list\b|Folders in host2 not in host1:|Checking SEARCH ALL\b)/) {
          $in_host1_folders = 0;
        } elsif ($line =~ /^\[(.+)\]\s*=\s*\[(.+)\]$/) {
          my $raw = $1;
          push @available, $raw unless $seen_available{$raw}++;
        } elsif ($line =~ /^\[(.+)\]$/) {
          my $folder = $1;
          push @available, $folder unless $seen_available{$folder}++;
        }
      }

      if ($line =~ /^Folders synced\s*:\s*([0-9]+\/[0-9]+)/) {
        $folders_synced = $1;
      }
    }
    close $fh;

    if ($saw_inbox_include && !$seen_missing{"INBOX"}++) {
      push @missing, "INBOX";
    }

    if (@missing) {
      my %ci_lookup;
      for my $folder (@available) {
        $ci_lookup{lc($folder)} //= $folder;
      }
      my @formatted;
      for my $wanted (@missing) {
        my $match = $ci_lookup{lc($wanted)};
        if (defined $match && $match ne $wanted) {
          push @formatted, "\x27$wanted\x27 (did you mean \x27$match\x27?)";
        } else {
          push @formatted, "\x27$wanted\x27";
        }
      }
      my $label = @missing == 1 ? "Selected source folder not found on host1" : "Selected source folders not found on host1";
      my $message = "$label: " . join(", ", @formatted);
      if (@available) {
        my @sorted = sort { lc($a) cmp lc($b) || $a cmp $b } @available;
        my $limit = 15;
        my @shown = @sorted > $limit ? @sorted[0 .. $limit - 1] : @sorted;
        $message .= ". Available folders: " . join(", ", @shown);
        if (@sorted > $limit) {
          $message .= sprintf(", ... (+%d more)", scalar(@sorted) - $limit);
        }
      }
      print $message;
      exit 1;
    }

    if ($folders_synced =~ /^0\/[0-9]+$/) {
      print "Configured folder selection synced no folders (Folders synced: $folders_synced). Check FOLDER_FILTER, FOLDER_INCLUDE, and FOLDER_EXCLUDE.";
      exit 1;
    }

    exit 0;
  ' "$output_file"
}

_mailbox_run_extract_adapter_error() {
  local adapter_exit="$1"
  local output_file="$2"

  if [[ "$adapter_exit" == "124" && -n "${RUN_TIMEOUT_SECONDS:-}" ]]; then
    printf 'imapsync timed out after %ss' "$RUN_TIMEOUT_SECONDS"
    return 0
  fi

  if [[ -f "$output_file" ]]; then
    sed -nE 's/^Exiting with return value ([0-9]+) \(([A-Z0-9_]+)\).*/imapsync exited with code \1 (\2)/p' "$output_file" | tail -n 1
  fi
}

mailbox_run_execute() (
  local lock_file="${LOCK_FILE:-/tmp/imapsync.lock}"
  local run_result="failure"
  local credential_dir="" adapter_pid="" lock_wait_pid="" adapter_exit=1 run_error=""
  local state_lock="${sync_job_state_dir}/run.lock"
  mkdir -p "$sync_job_state_dir" || return
  exec 10>"$state_lock" || return
  # One waiter per mailbox: scheduled overlaps must not overwrite the active run.
  if ! flock -n 10; then
    _mailbox_run_log "This mailbox already has an active or waiting run, skipping this cycle."
    return 0
  fi

  _mailbox_run_finish() {
    local messages=""
    if [[ -n "$credential_dir" && -f "${credential_dir}/output" ]]; then
      messages="$(sed -nE 's/^Messages transferred[[:space:]]*:[[:space:]]*([0-9]+).*/\1/p' "${credential_dir}/output" | tail -n 1)"
    fi
    sync_job_state_record_mailbox_run_finished "$run_result" "$adapter_exit" "$messages" "$run_error"
    [[ -z "$credential_dir" ]] || rm -rf -- "$credential_dir"
  }
  _mailbox_run_stop() {
    trap '' TERM INT
    if [[ -n "$lock_wait_pid" ]]; then
      kill "$lock_wait_pid" 2>/dev/null || true
      wait "$lock_wait_pid" 2>/dev/null || true
    fi
    if [[ -n "$adapter_pid" ]]; then
      kill -TERM -- "-$adapter_pid" 2>/dev/null || kill -TERM "$adapter_pid" 2>/dev/null || true
      local remaining=$((10#${SHUTDOWN_GRACE_SECONDS:-10}))
      while kill -0 -- "-$adapter_pid" 2>/dev/null && (( remaining > 0 )); do
        sleep 1
        remaining=$((remaining - 1))
      done
      kill -KILL -- "-$adapter_pid" 2>/dev/null || kill -KILL "$adapter_pid" 2>/dev/null || true
      wait "$adapter_pid" 2>/dev/null || true
    fi
    adapter_exit=143
    exit 143
  }
  trap _mailbox_run_finish EXIT
  trap _mailbox_run_stop TERM INT

  sync_job_state_record_mailbox_run_started || return
  mailbox_mirror_config_load || return
  mkdir -p "$(dirname "$lock_file")" || return

  if command -v flock >/dev/null 2>&1; then
    exec 9>"$lock_file" || return
    flock -w "${LOCK_WAIT_SECONDS:-0}" 9 &
    lock_wait_pid=$!
    if ! wait "$lock_wait_pid"; then
      _mailbox_run_log "Previous mailbox run still active for lock ${lock_file}, skipping this cycle."
      run_result="skipped"
      adapter_exit=0
      return 0
    fi
    lock_wait_pid=""
  fi

  local cmd
  credential_dir="$(mktemp -d)" || return
  chmod 700 "$credential_dir"
  local mailbox_password_file1="${PASSWORD1_FILE:-${credential_dir}/source}" mailbox_password_file2="${PASSWORD2_FILE:-${credential_dir}/destination}"
  if [[ -z "${PASSWORD1_FILE:-}" ]]; then
    (umask 077; printf '%s\n' "$PASSWORD1" > "$mailbox_password_file1") || return
  fi
  if [[ -z "${PASSWORD2_FILE:-}" ]]; then
    (umask 077; printf '%s\n' "$PASSWORD2" > "$mailbox_password_file2") || return
  fi
  _mailbox_run_build_command cmd

  if sync_job_state_is_dry_run; then
    _mailbox_run_log "Starting imapsync in dry-run mode..."
  else
    _mailbox_run_log "Starting imapsync..."
  fi

  local -a execution=(bash -c '"$@" 2>&1 | tee "$MAILBOX_RUN_OUTPUT"; exit "${PIPESTATUS[0]}"' bash "${cmd[@]}")
  if [[ -n "${RUN_TIMEOUT_SECONDS:-}" ]]; then
    execution=(timeout --kill-after="${SHUTDOWN_GRACE_SECONDS:-10}s" "${RUN_TIMEOUT_SECONDS}s" "${execution[@]}")
  fi
  MAILBOX_RUN_OUTPUT="${credential_dir}/output" setsid "${execution[@]}" 9>&- 10>&- &
  adapter_pid=$!
  if wait "$adapter_pid"; then
    if ! run_error="$(_mailbox_run_diagnose_selected_folders "${credential_dir}/output")"; then
      _mailbox_run_log "$run_error" >&2
      adapter_exit=1
      run_result="failure"
      return 1
    fi
    adapter_exit=0
    run_result="success"
    if sync_job_state_is_dry_run; then run_result="dry_run"; fi
    _mailbox_run_log "imapsync finished successfully."
    return 0
  else
    adapter_exit=$?
    run_error="$(_mailbox_run_extract_adapter_error "$adapter_exit" "${credential_dir}/output")"
    return "$adapter_exit"
  fi
)
