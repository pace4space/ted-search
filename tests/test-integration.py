#!/usr/bin/env python3
import requests
import sys
import json
import time
import os
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime

BASE_URL = os.environ.get("TARGET_URL", "http://localhost:80")
REPORT_FILE = os.environ.get("REPORT_FILE", "tests/test-report.json")
RESULTS = {"passed": 0, "failed": 0, "tests": []}


def record(name, passed, detail=""):
    status = "PASS" if passed else "FAIL"
    RESULTS["passed" if passed else "failed"] += 1
    RESULTS["tests"].append({"name": name, "status": status, "detail": detail})
    print(f"  [{status}] {name}" + (f" - {detail}" if detail else ""))


def health_checks():
    print("\n=== Health Checks ===")

    # Test 1: App responds
    try:
        r = requests.get(f"{BASE_URL}/actuator/health", timeout=5)
        record("App responds", r.status_code == 200, f"HTTP {r.status_code}")
    except requests.ConnectionError:
        record("App responds", False, "Connection refused")

    # Test 2: Health endpoint returns UP
    try:
        r = requests.get(f"{BASE_URL}/actuator/health", timeout=5)
        data = r.json()
        record("Health status is UP", data.get("status") == "UP", f"status={data.get('status')}")
    except Exception as e:
        record("Health status is UP", False, str(e))


def functional_tests():
    print("\n=== Functional Tests ===")

    # Test 3: Search returns valid JSON
    try:
        r = requests.get(f"{BASE_URL}/api/search", params={"q": "technology"}, timeout=10)
        data = r.json()
        record("Search returns valid JSON", isinstance(data, list), f"Type: {type(data).__name__}")
    except Exception as e:
        record("Search returns valid JSON", False, str(e))

    # Test 4: Response contains expected fields
    try:
        r = requests.get(f"{BASE_URL}/api/search", params={"q": "technology"}, timeout=10)
        data = r.json()
        if len(data) > 0:
            first = data[0]
            has_title = "title" in first
            has_author = "author" in first
            has_link = "link" in first
            all_fields = has_title and has_author and has_link
            record("Response has expected fields", all_fields,
                   f"title={has_title}, author={has_author}, link={has_link}")
        else:
            record("Response has expected fields", False, "Empty response")
    except Exception as e:
        record("Response has expected fields", False, str(e))

    # Test 5: Response fields are non-empty strings
    try:
        r = requests.get(f"{BASE_URL}/api/search", params={"q": "technology"}, timeout=10)
        data = r.json()
        if len(data) > 0:
            first = data[0]
            valid = all(isinstance(first.get(f), str) and len(first.get(f)) > 0
                        for f in ["title", "author", "link"])
            record("Fields are non-empty strings", valid)
        else:
            record("Fields are non-empty strings", False, "Empty response")
    except Exception as e:
        record("Fields are non-empty strings", False, str(e))

    # Test 6: Multiple results returned
    try:
        r = requests.get(f"{BASE_URL}/api/search", params={"q": "technology"}, timeout=10)
        data = r.json()
        record("Multiple results returned", len(data) > 1, f"Count: {len(data)}")
    except Exception as e:
        record("Multiple results returned", False, str(e))

    # Test 7: Empty query handled gracefully
    try:
        r = requests.get(f"{BASE_URL}/api/search", params={"q": ""}, timeout=10)
        record("Empty query handled", r.status_code < 500, f"HTTP {r.status_code}")
    except Exception as e:
        record("Empty query handled", False, str(e))

    # Test 8: Special characters handled gracefully
    try:
        r = requests.get(f"{BASE_URL}/api/search", params={"q": "!@#$%^&*()"}, timeout=10)
        record("Special characters handled", r.status_code < 500, f"HTTP {r.status_code}")
    except Exception as e:
        record("Special characters handled", False, str(e))


def performance_tests():
    print("\n=== Performance Tests ===")

    # Test 9: Response time for single request
    try:
        start = time.time()
        r = requests.get(f"{BASE_URL}/api/search", params={"q": "education"}, timeout=15)
        elapsed = time.time() - start
        record("Single request response time", r.status_code == 200, f"{elapsed:.3f}s")
    except Exception as e:
        record("Single request response time", False, str(e))

    # Test 10: Repeated query response times
    times = []
    try:
        for i in range(5):
            start = time.time()
            r = requests.get(f"{BASE_URL}/api/search", params={"q": "science"}, timeout=15)
            elapsed = time.time() - start
            times.append(elapsed)
        avg = sum(times) / len(times)
        record("Repeated query avg response time", True, f"{avg:.3f}s over {len(times)} requests")
    except Exception as e:
        record("Repeated query avg response time", False, str(e))

    # Test 11: Concurrent requests
    try:
        def make_request(_):
            start = time.time()
            r = requests.get(f"{BASE_URL}/api/search", params={"q": "design"}, timeout=15)
            return time.time() - start, r.status_code

        with ThreadPoolExecutor(max_workers=5) as executor:
            futures = [executor.submit(make_request, i) for i in range(10)]
            results = [f.result() for f in as_completed(futures)]

        all_ok = all(status == 200 for _, status in results)
        avg_time = sum(t for t, _ in results) / len(results)
        record("Concurrent requests (10)", all_ok, f"Avg: {avg_time:.3f}s, All 200: {all_ok}")
    except Exception as e:
        record("Concurrent requests (10)", False, str(e))


def print_summary():
    print(f"\n{'='*40}")
    print(f"TOTAL: {RESULTS['passed']} passed, {RESULTS['failed']} failed")
    print(f"{'='*40}")

    report = {
        "timestamp": datetime.now().isoformat(),
        "target_url": BASE_URL,
        "summary": {
            "passed": RESULTS["passed"],
            "failed": RESULTS["failed"],
            "total": RESULTS["passed"] + RESULTS["failed"],
        },
        "tests": RESULTS["tests"],
    }
    with open(REPORT_FILE, "w") as f:
        json.dump(report, f, indent=2)
    print(f"Report saved to: {REPORT_FILE}")


if __name__ == "__main__":
    print(f"Running tests against: {BASE_URL}")
    health_checks()
    functional_tests()
    performance_tests()
    print_summary()
    sys.exit(0 if RESULTS["failed"] == 0 else 1)