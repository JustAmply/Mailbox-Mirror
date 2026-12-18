FROM gilleslamiral/imapsync:latest@sha256:ece980cb0fd2806369975d2989a3e8d9fbf28d632cdd45a05961a1e511612ed5

USER root

RUN apt-get update \
    && apt-get install -y --no-install-recommends cron ca-certificates tzdata util-linux coreutils curl \
    && rm -rf /var/lib/apt/lists/*

COPY --chmod=755 docker/entrypoint.sh docker/run-imapsync.sh docker/cron-runner.sh \
    docker/healthcheck.sh /usr/local/bin/
COPY --chmod=755 docker/status.sh /usr/local/bin/mailbox-mirror-status
COPY --chmod=755 docker/monitor.sh /usr/local/bin/mailbox-mirror-monitor
COPY docker/config.sh docker/folder-options.sh docker/gmail-search1.pl docker/mailbox-run.sh \
    docker/notifications.sh docker/sync-job-state.sh /usr/local/lib/mailbox-mirror/

HEALTHCHECK --interval=30s --timeout=5s --start-period=5m --retries=3 CMD ["/usr/local/bin/healthcheck.sh"]

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
