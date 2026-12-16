FROM dovecot/dovecot:2.4.5-root@sha256:29d872466817e9f1bc5b4bb9a9702d16c4c56a42c934cfa32393b86ac4dbc2c2

RUN apt-get update \
    && apt-get install -y --no-install-recommends python3 \
    && chown vmail:vmail /srv/vmail \
    && rm -rf /var/lib/apt/lists/*

COPY dovecot.conf /etc/dovecot/dovecot.conf
COPY mailbox.py /test/mailbox.py
