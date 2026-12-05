<p align="center">
  <img src="docs/logo.png" alt="Mailbox Mirror logo" width="400">
</p>

# Mailbox Mirror

Copy mail from one IMAP mailbox to another. The default setup uses TLS, syncs
immediately and then every five minutes, and keeps destination-only mail.

## Start

You need Docker with Docker Compose and IMAP access to both mailboxes.

1. Copy [`.env.example`](.env.example) to `.env` for a new installation. Keep your
   existing `.env` when updating.
2. Fill in the host, user and password for the source (`1`) and destination (`2`).
   Use your provider's app password if required. Leave passwords single-quoted
   so `$` and `#` stay literal. Use a password file if the password contains a
   single quote. See [password files](docs/configuration.md#password-files).
3. For an optional preview, add `DRY_RUN=true` and remove any `--nodry` override.
4. Start and watch the first sync.

   ```bash
   docker compose up -d
   docker compose logs -f --tail 50
   ```

Press Ctrl+C to leave the logs. After a successful preview, set `DRY_RUN=false`
and apply the change.

## Everyday commands

| Task | Command |
| --- | --- |
| Check whether the container is healthy | `docker compose ps` |
| View recent activity | `docker compose logs --tail 100` |
| Inspect the last sync result (JSON) | `docker compose exec mailbox-mirror mailbox-mirror-status` |
| Apply changes to `.env` | `docker compose up -d` |
| Update to the published image | `docker compose pull` then `docker compose up -d` |
| Stop syncing | `docker compose stop` |

## More setup options

- [Multiple mailboxes](docs/configuration.md#multiple-mailboxes)
- [Configuration and examples](docs/configuration.md)
- [Development and tests](docs/development.md)
