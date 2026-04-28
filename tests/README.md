# TED Search Integration Test Suite

## Overview
Integration tests that validate a running TED Search deployment end-to-end. Tests are designed to run against any environment (local Docker Compose, EC2, ephemeral test environments) by configuring the `TARGET_URL` environment variable.

## Usage
```bash
# Run all tests (defaults to http://localhost:80)
./tests/run-tests.sh

# Run against a specific environment
TARGET_URL=http://<ec2-ip> ./tests/run-tests.sh

# Run individual suites
TARGET_URL=http://localhost:80 python3 tests/test-integration.py
TARGET_URL=http://localhost:80 python3 tests/cache-comparison.py
```

## Cache Comparison Workflow
The cache comparison is one of the key deliverables for the final demo. It requires two runs to produce a before/after comparison.

**Step 1 — Capture uncached baseline:**
Restart the memcached container to clear any existing cache, then stop it to force uncached behavior:
```bash
docker compose restart memcached
docker compose stop memcached
BASELINE_FILE=tests/baseline-uncached.json python3 tests/cache-comparison.py
```

**Step 2 — Capture cached performance:**
Start memcached back up so caching is active:
```bash
docker compose start memcached
BASELINE_FILE=tests/baseline-cached.json python3 tests/cache-comparison.py
```

When both `baseline-uncached.json` and `baseline-cached.json` exist, the script automatically prints a comparison summary with the percentage improvement.

## Remote Validation Tests (`test-remote.py`)
Separate from the integration tests above, `test-remote.py` runs only against a Terraform-provisioned EC2 environment during the `Remote Integration Tests` pipeline stage. While the integration tests validate that the **application code** works, the remote tests validate that the **deployment and infrastructure** are correct.

```bash
TARGET_URL=http://<ec2-ip> EXPECTED_BUILD_NUMBER=42 python3 tests/test-remote.py
```

### Deployment Verification
Confirms that what was deployed is actually running and functional:
- **Full stack health** — hits `/actuator/health` through nginx to confirm the entire container chain (nginx -> app -> memcached) is cooperating, not just that the app process started.
- **Build version match** — queries `/actuator/info` and checks that the running build matches the `EXPECTED_BUILD_NUMBER` passed from the pipeline. Skips gracefully if the endpoint isn't exposed.
- **End-to-end search** — performs a real search query through the proxy to prove the deployed app serves actual data, not just health checks.
- **Cache layer** — hits `/api/summary` twice for the same talk to confirm memcached is in the loop and serving cached responses.

### Infrastructure Validation
Confirms the Terraform-provisioned infrastructure is configured as expected:
- **Port 80 open** — verifies HTTP traffic can reach the instance.
- **Port 22 closed** — verifies SSH is not publicly accessible (CI sets `allowed_ssh_cidrs = []`).
- **Port 9191 closed** — verifies the Spring Boot app port is not directly exposed; traffic must go through nginx.
- **Nginx serving traffic** — checks the `Server` response header to confirm requests go through the proxy, not directly to the app.
- **Proxy forwarding** — validates that proxied requests return valid responses.
- **Clean error handling** — hits a non-existent route and expects a proper 404/405 rather than a raw upstream error.
- **Static content path** — confirms nginx handles `/static/` requests directly without returning a 502.

### Output
Generates `tests/remote-test-report.json` with per-test pass/fail/skip results. Tests that require unavailable information (e.g., `/actuator/info` not exposed) are marked as skipped rather than failed.

## Test Depth Decisions

### Health Checks — Shallow
We check that `/actuator/health` returns HTTP 200 and status `UP`. We don't validate individual health indicators (disk space, db connections) because at this stage the app has no external dependencies that would surface in sub-indicators. This is a smoke check to confirm the app is alive.

### Functional Tests — Moderate
We validate the JSON structure (correct type, expected fields present, non-empty values) and confirm the API returns multiple results for a known query. For invalid input (empty query, special characters), we assert the server doesn't crash (no 5xx) rather than asserting specific error formats — the app doesn't document a strict error contract, so checking for graceful handling is more appropriate than asserting exact responses.

We intentionally skip full JSON schema validation. The response fields (`title`, `author`, `link`, `description`) are simple strings with no nested objects or complex types, so field-presence checks are sufficient.

### Performance Tests — Baseline Recording
We measure single request time, repeated query averages, and concurrent request handling. These are recorded as baselines, not asserted against thresholds. The cache comparison scenario (`cache-comparison.py`) runs 20 identical queries against the `/api/summary` endpoint and saves all timings for direct comparison between cached and uncached runs. The summary endpoint is where `@Cacheable` is applied — it makes external HTTP calls to TED.com for oEmbed data, which is the expensive operation that Memcached caches.

## Structured Output
- **Exit codes**: 0 = all passed, 1 = any failure. CI pipelines can consume this directly.
- **JSON report**: `tests/test-report.json` is generated after each run with timestamps, per-test results, and a pass/fail summary.
- **Baseline files**: `tests/baseline-uncached.json` and `tests/baseline-cached.json` store cache comparison timings.

## Test Data and Cleanup
These tests are read-only — they query the search API but don't modify any state. The app searches a static dataset of TED Talks baked into the application, so there's no external test data to set up or tear down. The search queries used ("technology", "science", "education", "design") are chosen because they reliably return results from this dataset.

No cleanup is needed because:
- No data is written to the application
- No containers are started or stopped (tests run against an already-running deployment)
- Cache entries created by search queries expire naturally via the configured TTL

## File Structure
```
tests/
├── run-tests.sh                # Entry point for integration tests
├── test-integration.py         # Health, functional, and performance tests
├── test-remote.py              # Deployment verification and infrastructure validation
├── cache-comparison.py         # Cache performance scenario
├── test-report.json            # Generated: integration test results
├── remote-test-report.json     # Generated: remote validation results
├── baseline-uncached.json      # Generated: uncached performance baseline
├── baseline-cached.json        # Generated: cached performance results
└── README.md                   # This file
```

## Requirements
- Python 3 with `requests` library (`pip install requests`)
- A running TED Search deployment accessible at `TARGET_URL`
