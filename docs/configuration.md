# Configuration

[Back to setup](../README.md)

## Settings reference

`1` is the source mailbox; `2` is the destination. Booleans use `true` or `false`.
Time and size limits are positive whole numbers; `LOCK_WAIT_SECONDS` also accepts 0.

| Setting | Default | Purpose |
| --- | --- | --- |
| `HOST1`, `USER1`, `HOST2`, `USER2` | Required | IMAP servers and usernames |
| `PASSWORD1`, `PASSWORD2` | Required unless a file is set | Mailbox passwords |
| `PASSWORD1_FILE`, `PASSWORD2_FILE` | Unset | Read the password from a mounted file; takes precedence over the password variable |
| `PORT1`, `PORT2` | Adapter default (993 with TLS) | Override the IMAP port |
| `SSL1`, `SSL2` | `true` | Request implicit TLS; `false` leaves transport negotiation to imapsync |
| `AUTHMECH1`, `AUTHMECH2` | Automatic | Force an authentication mechanism |
| `CRON_SCHEDULE` | `*/5 * * * *` | Sync schedule; standard five-field cron syntax or a supported macro such as `@hourly` |
| `RUN_ON_STARTUP` | `true` | Sync immediately when the container starts |
| `DRY_RUN` | `false` | Preview operations without copying or deleting mail |
| `FOLDER_FILTER` | All folders | Select one source folder, for example `INBOX` |
| `FOLDER_INCLUDE` | Unset | Select multiple source folders, one per line |
| `FOLDER_EXCLUDE` | Unset | Exclude folders by regular expression, one per line |
| `FOLDER_MAP` | Automatic mapping | Set `source=destination` folder pairs, one per line |
| `DESTINATION_PREFIX` | Unset | Prefix destination folder names, for example `Source/` |
| `MAXAGE_DAYS` | Unset | Limit the age of messages considered by imapsync |
| `SYNC_MODE` | `additive` | Preserve destination-only messages; `mirror` opts into deletion |
| `ALLOW_DELETIONS` | `false` | Required for `SYNC_MODE=mirror` |
| `SYNC_FLAGS` | `true` | Resync read and custom flags from source; `false` preserves destination flag changes |
| `HEALTHCHECK_MAX_AGE_MINUTES` | Unset | Detect missing successful runs |
| `HEALTHCHECK_MAX_RUN_MINUTES` | Unset | Detect an overlong active run |
| `RUN_TIMEOUT_SECONDS` | Unset | Terminate an overlong adapter execution |
| `SHUTDOWN_GRACE_SECONDS` | `10` | Time to stop before forced termination |
| `LOCK_FILE` | `/tmp/imapsync.lock` | Lock path inside the container |
| `LOCK_WAIT_SECONDS` | `0` | Wait for the shared lock; 0 skips immediately if busy |
| `WEBHOOK_URL` | Unset | Send JSON failure/recovery events to this endpoint |
| `WEBHOOK_FAILURE_THRESHOLD` | `3` | Failed runs required for a failure alert |
| `MAX_LOG_SIZE_MB` | `10` | Rotate the active log before a run once it reaches this size |
| `IMAPSYNC_EXTRA_ARGS` | Unset | Advanced adapter flags, split on whitespace; shell quoting is not interpreted |
| `TZ` | `Europe/Berlin` in Compose | Time zone for scheduling |

## Multiple mailboxes

For a new setup, copy [`.env.multi-mailbox.example`](../.env.multi-mailbox.example)
to `.env`. Fill in the six values for each mailbox you need. If they share a
destination, repeat its three values for each source.

The template selects the multi-mailbox Compose file. **Start only the configured
services**.

```bash
docker compose up -d mailbox-mirror-a mailbox-mirror-b
docker compose logs -f --tail 50
```

Use the same service names when applying changes. To inspect mailbox A, run the
status command in its container.

```bash
docker compose exec mailbox-mirror-a mailbox-mirror-status
```

For an existing installation, keep your `.env`. Select the file with
`COMPOSE_FILE=docker-compose.multi-mailbox.yml` or `docker compose -f docker-compose.multi-mailbox.yml`.

Each mailbox defaults to INBOX only, runs every 15 minutes at staggered
five-minute offsets, and skips the initial sync. The shared lock allows one
adapter at a time.

Prefix mailbox-specific settings with `MAILBOX_A_`, `MAILBOX_B_`, or `MAILBOX_C_`.
Schedule, startup, time zone and the shared lock path are set per service.
Find every mapped key in the [multi-mailbox Compose file](../docker-compose.multi-mailbox.yml).
The example clears A's default filter, selects two folders, and sets a lock wait.

```dotenv
MAILBOX_A_FOLDER_FILTER=
MAILBOX_A_FOLDER_INCLUDE='INBOX
Sent Items'
MAILBOX_A_LOCK_WAIT_SECONDS=240
```

## Password files

Mount password files read-only with a Compose override or Compose secrets. Point
`PASSWORD1_FILE` and `PASSWORD2_FILE` to the paths **inside the container**. The
first line takes precedence over the corresponding password variable. Keep the
files outside version control and restrict host and container access.

## Health and time limits

Allow time for the first copy when choosing a freshness limit. A new container
gets one freshness interval to record success. A failed run is unhealthy
immediately. Preview and actual syncs track freshness separately.

`HEALTHCHECK_MAX_RUN_MINUTES` reports an overlong run. `RUN_TIMEOUT_SECONDS`
terminates it with exit code 124, or 137 if forced. If you increase
`SHUTDOWN_GRACE_SECONDS`, allow enough `stop_grace_period` in Compose.

Use freshness monitoring to detect mailboxes that repeatedly lose access to the
shared lock. The lock does not guarantee wait order.

For status history across container replacement, mount a separate volume per
mailbox at `/var/lib/imapsync`. Status JSON uses `null` for unavailable metrics
and reports `last_error` for failed runs.

## Folders and deletion

Use single-quoted multiline values in `.env` for lists and folder names with
spaces.

```dotenv
FOLDER_INCLUDE='INBOX
Sent Items'
FOLDER_EXCLUDE='^Trash$
^Spam$'
FOLDER_MAP='Sent Items=Archive/Sent'
DESTINATION_PREFIX=Source/
```

- `FOLDER_INCLUDE` and `FOLDER_FILTER` select source folders. `INBOX` is matched
  case-insensitively per RFC 3501/9051 (working with both `INBOX` and providers
  like Yahoo that list `Inbox`); all other folder names are matched literally
  and case-sensitively.
- Mailbox Mirror matches messages by `Message-Id` (`--useheader Message-Id`) by
  default unless `--useheader` or `--nouseheader` is set in
  `IMAPSYNC_EXTRA_ARGS`, avoiding false re-copies when servers differ in how
  they return `Received` headers.
- When `FOLDER_FILTER` or `FOLDER_INCLUDE` is set, the run fails (marking the
  container unhealthy) if any requested folder is missing on the source server
  or zero folders are synced, recording an actionable `last_error` (including
  available source folders and case suggestions) in logs, healthcheck output,
  `mailbox-mirror-status`, and webhook alerts.
- `FOLDER_MAP` routes selected folders. An explicit destination is a complete
  name and bypasses the prefix.
- Include the destination's folder separator in `DESTINATION_PREFIX`. Setting a
  prefix disables automatic special-folder mapping.

Additive mode (`SYNC_FLAGS=true`) also resyncs flags on matching messages. For
inbox-aggregation workflows (reading and archiving mail in the destination
without logging into the source), set `SYNC_FLAGS=false` (`--noresyncflags`) so
destination flag changes are preserved. When mirroring only `INBOX` in additive
mode with `SYNC_FLAGS=false` and no custom `--search`/`--search1` flags,
Mailbox Mirror also checks any RFC 6154 `\All`, `\Archive`, `\Trash`, and
`\Junk` folders on the destination by `Message-ID` so archived or trashed
messages are not re-delivered to `INBOX` without requiring a cache volume.
If the check fails or returns incomplete header data, the run stops before
copying mail. The next scheduled run checks again. This protection requires
a Message-ID and a destination that advertises the relevant special-use folder.
A source move copies mail
to the new folder and leaves the old destination copy. Built-in modes leave
source mail intact.

Mirror mode requires **both** `SYNC_MODE=mirror` and `ALLOW_DELETIONS=true`. It
removes unmatched messages in corresponding destination folders and keeps
destination-only folders. Preview with `DRY_RUN=true`, especially when using
filters. Use additive mode when sources share destination folders or you need
to keep destination-only mail.

`IMAPSYNC_EXTRA_ARGS` can enable deletion independently of `ALLOW_DELETIONS`.
Use the folder settings for names with spaces. Add `--releasecheck` to opt in to
upstream release lookups. If you explicitly set `--useuid`, manage a persistent
cache across container replacements. Existing duplicates require separate cleanup.

## Notifications

Set `WEBHOOK_URL` to an HTTP(S) endpoint accepting generic JSON POST requests.
The monitor sends an `alert` per incident and a `recovery` after a successful
run. Alert reasons are `failure`, `stale` and `run_timeout`, and payloads
include `last_error` when present. The monitor retries
failed deliveries on the next check. Allow for duplicates if the acknowledgment
is lost.

Use distinct endpoint paths to identify mailboxes. Persist the sync state
directory to keep notification history across container replacement.
