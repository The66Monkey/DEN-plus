# Validation

```bash
# Install ShellCheck, jq, OpenSSL, Python 3, PyYAML and Docker Compose first.
# Clone core DEN alongside this repository, or set DEN_CORE_CHECKOUT.
bash tests/run.sh
```

The suite covers settings and compatibility checks, integration and Compose
generation, backup state, audiobook processing, retrieval, model routing, NAS,
BOINC and VidBee. It does not deploy services.

## Optional live tests

`tests/matrix-live.py` tests the bot against an isolated Synapse named
`matrix.example.test`. Set `MATRIX_TEST_QUICK_LOGIN=yes` to test quick login
with the dummy account `pilot@example.test` and `tests/matrix-mock-imap.py` at
`imap.example.test:993`; the test bridge must trust its test TLS certificate.
Run it inside the isolated Synapse container with `MATRIX_TEST_PASSWORD` set
to the test administrator's password.

Retrieval smoke tests are documented in [retrieval](retrieval.md). The optional
`python3 -B tests/continue-live.py` exercises a local model and tool handlers,
not the editor UI; see [local coding](local-coding.md). These tests are not part
of the default suite.

A destructive full-server restore has not been tested.
