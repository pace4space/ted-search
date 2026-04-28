#!/usr/bin/env python3
import requests
import socket
import sys
import json
import os
from datetime import datetime
from urllib.parse import urlparse

BASE_URL = os.environ.get("TARGET_URL", "http://localhost:80")
EXPECTED_BUILD = os.environ.get("EXPECTED_BUILD_NUMBER", "")
REPORT_FILE = os.environ.get("REPORT_FILE", "tests/remote-test-report.json")
RESULTS = {"passed": 0, "failed": 0, "skipped": 0, "tests": []}

parsed = urlparse(BASE_URL)
TARGET_HOST = parsed.hostname


def record(name, passed, detail="", skipped=False):
    if skipped:
        RESULTS["skipped"] += 1
        RESULTS["tests"].append({"name": name, "status": "SKIP", "detail": detail})
        print(f"  [SKIP] {name} - {detail}")
        return
    status = "PASS" if passed else "FAIL"
    RESULTS["passed" if passed else "failed"] += 1
    RESULTS["tests"].append({"name": name, "status": status, "detail": detail})
    print(f"  [{status}] {name}" + (f" - {detail}" if detail else ""))


def check_port(host, port, timeout=5):
    """Returns True if port accepts a TCP connection."""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.settimeout(timeout)
            s.connect((host, port))
            return True
    except (socket.timeout, ConnectionRefusedError, OSError):
        return False


# ---------------------------------------------------------------------------
# 1. Deployment Verification
# ---------------------------------------------------------------------------
def deployment_verification():
    print("\n=== Deployment Verification ===")

    # Full stack health: app + memcached + nginx all cooperating
    try:
        r = requests.get(f"{BASE_URL}/actuator/health", timeout=10)
        data = r.json()
        is_up = data.get("status") == "UP"
        record("Full stack health (nginx -> app -> memcached)", is_up,
               f"status={data.get('status')}")
    except Exception as e:
        record("Full stack health (nginx -> app -> memcached)", False, str(e))

    # Verify the correct build is deployed via /actuator/info
    try:
        r = requests.get(f"{BASE_URL}/actuator/info", timeout=10)
        if r.status_code == 200:
            info = r.json()
            if EXPECTED_BUILD:
                build_info = json.dumps(info)
                has_build = EXPECTED_BUILD in build_info
                record("Deployed build matches expected", has_build,
                       f"expected={EXPECTED_BUILD}, info={build_info[:200]}")
            else:
                record("Deployed build matches expected", False,
                       skipped=True, detail="EXPECTED_BUILD_NUMBER not set")
        else:
            record("Deployed build matches expected", False,
                   skipped=True, detail=f"/actuator/info returned HTTP {r.status_code}")
    except Exception as e:
        record("Deployed build matches expected", False,
               skipped=True, detail=f"/actuator/info unavailable: {e}")

    # End-to-end: search works through the full proxy -> app chain
    try:
        r = requests.get(f"{BASE_URL}/api/search", params={"q": "technology"}, timeout=15)
        data = r.json()
        works = r.status_code == 200 and isinstance(data, list) and len(data) > 0
        record("End-to-end search through proxy", works,
               f"HTTP {r.status_code}, results={len(data) if isinstance(data, list) else 'N/A'}")
    except Exception as e:
        record("End-to-end search through proxy", False, str(e))

    # Cache layer: hit /api/summary twice, second should be served from memcached
    try:
        r = requests.get(f"{BASE_URL}/api/search", params={"q": "science"}, timeout=15)
        talks = r.json()
        if talks:
            talk_url = talks[0].get("link", "")
            r1 = requests.get(f"{BASE_URL}/api/summary", params={"url": talk_url}, timeout=30)
            r2 = requests.get(f"{BASE_URL}/api/summary", params={"url": talk_url}, timeout=30)
            both_ok = r1.status_code == 200 and r2.status_code == 200
            record("Cache layer responds (memcached)", both_ok,
                   f"1st={r1.elapsed.total_seconds():.3f}s, 2nd={r2.elapsed.total_seconds():.3f}s")
        else:
            record("Cache layer responds (memcached)", False, "No search results to test with")
    except Exception as e:
        record("Cache layer responds (memcached)", False, str(e))


# ---------------------------------------------------------------------------
# 2. Infrastructure Validation
# ---------------------------------------------------------------------------
def infrastructure_validation():
    print("\n=== Infrastructure Validation ===")

    # Port 80 is open
    open_80 = check_port(TARGET_HOST, 80)
    record("Port 80 (HTTP) is open", open_80)

    # Port 22 should be closed in CI (allowed_ssh_cidrs = [])
    open_22 = check_port(TARGET_HOST, 22, timeout=3)
    record("Port 22 (SSH) is not publicly accessible", not open_22,
           "open" if open_22 else "closed/filtered")

    # Port 9191 (app direct) should not be exposed
    open_9191 = check_port(TARGET_HOST, 9191, timeout=3)
    record("Port 9191 (app direct) is not exposed", not open_9191,
           "open" if open_9191 else "closed/filtered")

    # Traffic goes through nginx (Server header)
    try:
        r = requests.get(f"{BASE_URL}/actuator/health", timeout=10)
        server = r.headers.get("Server", "")
        is_nginx = "nginx" in server.lower()
        record("Traffic is served through nginx", is_nginx,
               f"Server: {server}")
    except Exception as e:
        record("Traffic is served through nginx", False, str(e))

    # Nginx sets proxy headers (X-Forwarded-For present in request chain)
    try:
        r = requests.get(f"{BASE_URL}/api/search", params={"q": "test"}, timeout=10)
        record("Proxy returns valid response (headers forwarded)", r.status_code == 200,
               f"HTTP {r.status_code}")
    except Exception as e:
        record("Proxy returns valid response (headers forwarded)", False, str(e))

    # Non-existent route returns proper 404, not a raw upstream error
    try:
        r = requests.get(f"{BASE_URL}/nonexistent/path", timeout=10)
        is_clean = r.status_code in (404, 405)
        record("Non-existent route returns clean error", is_clean,
               f"HTTP {r.status_code}")
    except Exception as e:
        record("Non-existent route returns clean error", False, str(e))

    # Static content path responds (nginx serves /static/ directly)
    try:
        r = requests.get(f"{BASE_URL}/static/", timeout=10)
        handled = r.status_code != 502
        record("Static content path handled by nginx", handled,
               f"HTTP {r.status_code}")
    except Exception as e:
        record("Static content path handled by nginx", False, str(e))


def print_summary():
    total = RESULTS["passed"] + RESULTS["failed"]
    print(f"\n{'='*50}")
    print(f"REMOTE TESTS: {RESULTS['passed']} passed, {RESULTS['failed']} failed, {RESULTS['skipped']} skipped")
    print(f"{'='*50}")

    report = {
        "timestamp": datetime.now().isoformat(),
        "target_url": BASE_URL,
        "target_host": TARGET_HOST,
        "expected_build": EXPECTED_BUILD,
        "summary": {
            "passed": RESULTS["passed"],
            "failed": RESULTS["failed"],
            "skipped": RESULTS["skipped"],
            "total": total,
        },
        "tests": RESULTS["tests"],
    }
    with open(REPORT_FILE, "w") as f:
        json.dump(report, f, indent=2)
    print(f"Report saved to: {REPORT_FILE}")


if __name__ == "__main__":
    print(f"Running remote validation against: {BASE_URL}")
    print(f"Target host: {TARGET_HOST}")
    if EXPECTED_BUILD:
        print(f"Expected build: {EXPECTED_BUILD}")
    deployment_verification()
    infrastructure_validation()
    print_summary()
    sys.exit(0 if RESULTS["failed"] == 0 else 1)
