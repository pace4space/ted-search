#!/usr/bin/env python3
import requests
import time
import json
import os
import sys

BASE_URL = os.environ.get("TARGET_URL", "http://localhost:80")
SEARCH_QUERY = "technology"
ITERATIONS = 20
OUTPUT_FILE = os.environ.get("BASELINE_FILE", "tests/baseline-performance.json")


def run_cache_scenario():
    print(f"Running cache comparison scenario against: {BASE_URL}")

    # First, get a real TED talk URL from the search endpoint
    print(f"Fetching talk URLs via /api/search?q={SEARCH_QUERY}...")
    r = requests.get(f"{BASE_URL}/api/search", params={"q": SEARCH_QUERY}, timeout=15)
    talks = r.json()
    if len(talks) == 0:
        print("FAIL: No search results found")
        sys.exit(1)

    talk_url = talks[0]["link"]
    print(f"Testing /api/summary with: {talk_url}")
    print(f"Iterations: {ITERATIONS}\n")

    times = []
    for i in range(ITERATIONS):
        start = time.time()
        r = requests.get(f"{BASE_URL}/api/summary", params={"url": talk_url}, timeout=30)
        elapsed = time.time() - start
        times.append(elapsed)
        print(f"  Request {i+1:2d}: {elapsed:.4f}s (HTTP {r.status_code})")

    first = times[0]
    rest = times[1:]
    avg_all = sum(times) / len(times)
    avg_rest = sum(rest) / len(rest) if rest else 0
    min_time = min(times)
    max_time = max(times)

    results = {
        "url": BASE_URL,
        "endpoint": "/api/summary",
        "talk_url": talk_url,
        "iterations": ITERATIONS,
        "first_request_s": round(first, 4),
        "avg_all_s": round(avg_all, 4),
        "avg_after_first_s": round(avg_rest, 4),
        "min_s": round(min_time, 4),
        "max_s": round(max_time, 4),
        "all_times_s": [round(t, 4) for t in times],
    }

    print(f"\n{'='*40}")
    print(f"First request:     {first:.4f}s")
    print(f"Avg (all):         {avg_all:.4f}s")
    print(f"Avg (after first): {avg_rest:.4f}s")
    print(f"Min:               {min_time:.4f}s")
    print(f"Max:               {max_time:.4f}s")
    print(f"{'='*40}")

    with open(OUTPUT_FILE, "w") as f:
        json.dump(results, f, indent=2)
    print(f"\nResults saved to: {OUTPUT_FILE}")

    # If both baseline files exist, print comparison
    uncached_path = "tests/baseline-uncached.json"
    cached_path = "tests/baseline-cached.json"
    if os.path.exists(uncached_path) and os.path.exists(cached_path):
        with open(uncached_path) as f:
            uncached = json.load(f)
        with open(cached_path) as f:
            cached = json.load(f)
        print(f"\n{'='*40}")
        print("CACHE COMPARISON")
        print(f"{'='*40}")
        print(f"  Uncached avg: {uncached['avg_after_first_s']:.4f}s")
        print(f"  Cached avg:   {cached['avg_after_first_s']:.4f}s")
        if uncached['avg_after_first_s'] > 0:
            improvement = ((uncached['avg_after_first_s'] - cached['avg_after_first_s']) / uncached['avg_after_first_s']) * 100
            print(f"  Improvement:  {improvement:.1f}%")
        print(f"{'='*40}")


if __name__ == "__main__":
    run_cache_scenario()