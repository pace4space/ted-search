#!/bin/bash
IMAGE_NAME="${1:-embedash:1.1}"
PORT=9191
TIMEOUT=30
 
CONTAINER_ID=$(docker run -d -p $PORT:$PORT "$IMAGE_NAME")
 
if [ -z "$CONTAINER_ID" ]; then
  echo "FAIL: Could not start container"
  exit 1
fi
 
echo "Waiting for container to start..."
ELAPSED=0
while [ $ELAPSED -lt $TIMEOUT ]; do
  RESPONSE=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:$PORT/actuator/health 2>/dev/null)
  if [ "$RESPONSE" = "200" ]; then
    echo "PASS: Container is healthy (HTTP 200 on /actuator/health)"
    docker stop "$CONTAINER_ID" > /dev/null
    docker rm "$CONTAINER_ID" > /dev/null
    exit 0
  fi
  sleep 2
  ELAPSED=$((ELAPSED + 2))
done
 
echo "FAIL: Container did not respond within ${TIMEOUT}s"
docker logs "$CONTAINER_ID"
docker stop "$CONTAINER_ID" > /dev/null
docker rm "$CONTAINER_ID" > /dev/null
exit 1
 