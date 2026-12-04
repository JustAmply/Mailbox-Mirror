FROM gilleslamiral/imapsync:latest@sha256:ece980cb0fd2806369975d2989a3e8d9fbf28d632cdd45a05961a1e511612ed5 AS runtime

USER root

RUN apt-get update \
    && apt-get install -y --no-install-recommends cron ca-certificates tzdata util-linux coreutils curl \
    && mkdir -p /usr/local/lib/mailbox-mirror \
    && rm -rf /var/lib/apt/lists/*

FROM runtime AS adapter

RUN apt-get update && apt-get install -y --no-install-recommends patch
COPY docker/imapsync-checkpoints.patch /tmp/imapsync-checkpoints.patch
COPY docker/imapclient-fetch.patch /tmp/imapclient-fetch.patch
COPY docker/MailboxMirror/ /usr/local/lib/mailbox-mirror/MailboxMirror/
RUN mkdir -p /usr/local/lib/mailbox-mirror/Mail \
    && cp "$(perl -MMail::IMAPClient -e 'print $INC{"Mail/IMAPClient.pm"}')" /usr/local/lib/mailbox-mirror/Mail/IMAPClient.pm \
    && patch --batch --fuzz=0 /usr/local/lib/mailbox-mirror/Mail/IMAPClient.pm /tmp/imapclient-fetch.patch \
    && patch --batch --fuzz=0 /usr/bin/imapsync /tmp/imapsync-checkpoints.patch \
    && perl -c /usr/bin/imapsync

FROM runtime

COPY --from=adapter /usr/bin/imapsync /usr/bin/imapsync
COPY --from=adapter /usr/local/lib/mailbox-mirror/ /usr/local/lib/mailbox-mirror/

COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY docker/run-imapsync.sh /usr/local/bin/run-imapsync.sh
COPY docker/cron-runner.sh /usr/local/bin/cron-runner.sh
COPY docker/healthcheck.sh /usr/local/bin/healthcheck.sh
COPY docker/status.sh /usr/local/bin/mailbox-mirror-status
COPY docker/folder-options.sh /usr/local/lib/mailbox-mirror/folder-options.sh
COPY docker/notifications.sh /usr/local/lib/mailbox-mirror/notifications.sh
COPY docker/monitor.sh /usr/local/bin/mailbox-mirror-monitor
COPY docker/config.sh /usr/local/lib/mailbox-mirror/config.sh
COPY docker/mailbox-run.sh /usr/local/lib/mailbox-mirror/mailbox-run.sh
COPY docker/sync-job-state.sh /usr/local/lib/mailbox-mirror/sync-job-state.sh

RUN chmod +x /usr/local/bin/entrypoint.sh \
    /usr/local/bin/run-imapsync.sh \
    /usr/local/bin/cron-runner.sh \
    /usr/local/bin/healthcheck.sh \
    /usr/local/bin/mailbox-mirror-status \
    /usr/local/bin/mailbox-mirror-monitor \
    && touch /var/log/imapsync.log

HEALTHCHECK --interval=30s --timeout=5s --start-period=5m --retries=3 CMD ["/usr/local/bin/healthcheck.sh"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
