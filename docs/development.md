# Development

[Back to setup](../README.md)

## Test the current checkout

Use Bash (Git Bash on Windows) with Docker Compose installed:

```bash
bash tests/test.sh
```

To exercise the current checkout in Docker, build the local image and run the
container suites.

```bash
docker build --tag mailbox-mirror:smoke-test .
bash tests/container-smoke-test.sh
bash tests/runtime-container-test.sh
bash tests/webhook-container-test.sh
bash tests/imap-integration-test.sh
```

The Compose setup in the README uses the published image. The test suites use
synthetic mail and credentials, with two disposable Dovecot servers on an
internal network for IMAP integration. Builds can download images and packages.
