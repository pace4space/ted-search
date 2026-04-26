#!/bin/bash
TARGET_URL="${TARGET_URL:-http://localhost:80}"
export TARGET_URL

echo "============================================"
echo "TED Search Integration Test Suite"
echo "Target: $TARGET_URL"
echo "============================================"

# Run integration tests
python3 tests/test-integration.py
TEST_EXIT=$?

# Run cache comparison scenario
echo ""
echo "============================================"
echo "Cache Comparison Scenario"
echo "============================================"
BASELINE_FILE="tests/baseline-cached.json" python3 tests/cache-comparison.py
CACHE_EXIT=$?

# Overall result
if [ $TEST_EXIT -eq 0 ] && [ $CACHE_EXIT -eq 0 ]; then
  echo ""
  echo "ALL TESTS PASSED"
  exit 0
else
  echo ""
  echo "SOME TESTS FAILED"
  exit 1
fi