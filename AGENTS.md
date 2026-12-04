# Mailbox Mirror

- Run `bash tests/test.sh` for every change. Use Git Bash on Windows.
- For changes to `Dockerfile`, `docker/*.sh`, the image-build workflow, or the container smoke test, build `mailbox-mirror:smoke-test` and run `bash tests/container-smoke-test.sh`. Keep the smoke test network-isolated and use fake credentials to check the container lifecycle.
- When changing an environment option, align `.env.example`, Compose, runtime validation, the README, and contract tests. Keep documented `.env` overrides working and assert Compose defaults can be overridden in `tests/compose-config-test.sh`.
- Keep `.env` and real mailbox credentials out of Git. Use unmistakably fake values in tests and examples.
