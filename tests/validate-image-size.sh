#!/bin/bash
IMAGE_NAME="${1:-embedash:1.1}"
MAX_SIZE_MB=500
 
SIZE_BYTES=$(docker image inspect "$IMAGE_NAME" --format='{{.Size}}' 2>/dev/null)
 
if [ -z "$SIZE_BYTES" ]; then
  echo "FAIL: Image '$IMAGE_NAME' not found"
  exit 1
fi
 
SIZE_MB=$((SIZE_BYTES / 1024 / 1024))
 
if [ "$SIZE_MB" -ge "$MAX_SIZE_MB" ]; then
  echo "FAIL: Image size is ${SIZE_MB}MB (limit: ${MAX_SIZE_MB}MB)"
  exit 1
fi
 
echo "PASS: Image size is ${SIZE_MB}MB (limit: ${MAX_SIZE_MB}MB)"