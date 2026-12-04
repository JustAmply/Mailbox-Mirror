FROM dovecot/dovecot:2.4.5-root@sha256:f5b0afa9a3298ea84f4a6dd9afdb4be3361a985fd4a54c4c0aca4f5c31472eb2

RUN apt-get update \
    && apt-get install -y --no-install-recommends python3 \
    && chown vmail:vmail /srv/vmail \
    && rm -rf /var/lib/apt/lists/*

COPY dovecot.conf /etc/dovecot/dovecot.conf
COPY mailbox.py /test/mailbox.py
