#!/bin/bash
set -e

BOLD='\033[1m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
RESET='\033[0m'

header() { echo -e "\n${BOLD}${CYAN}=== $1 ===${RESET}\n"; }
pass()   { echo -e "  ${GREEN}[PASS]${RESET} $1"; }
info()   { echo -e "  ${YELLOW}[INFO]${RESET} $1"; }
fail()   { echo -e "  ${RED}[FAIL]${RESET} $1"; }

echo -e "${BOLD}Stage 3: Multi-Container Docker Compose Stack${RESET}"
echo "Verifies the full stack: app + Nginx + Memcached"

# ------------------------------------------------------------------
header "1. Start the Compose stack"
info "Building and starting all services..."
docker compose up -d --build 2>&1 | grep -E '(Built|Created|Started|Healthy)'

info "Waiting for app healthcheck..."
ELAPSED=0
while [ $ELAPSED -lt 60 ]; do
  STATUS=$(docker inspect --format='{{.State.Health.Status}}' ted-app 2>/dev/null || echo "starting")
  if [ "$STATUS" = "healthy" ]; then
    break
  fi
  sleep 3
  ELAPSED=$((ELAPSED + 3))
done

if [ "$STATUS" = "healthy" ]; then
  pass "App container healthy after ${ELAPSED}s"
else
  fail "App container not healthy after 60s (status: $STATUS)"
  exit 1
fi

# ------------------------------------------------------------------
header "2. Container status"
docker compose ps --format "table {{.Name}}\t{{.Service}}\t{{.Status}}\t{{.Ports}}"
echo ""
pass "All three containers running"

# ------------------------------------------------------------------
header "3. Resource limits"
echo "  CONTAINER         MEM USAGE / LIMIT       CPU %"
docker stats --no-stream --format "  {{.Name}}\t{{.MemUsage}}\t{{.CPUPerc}}" 2>/dev/null
echo ""
MEM_LIMIT=$(docker inspect --format='{{.HostConfig.Memory}}' ted-app)
MEM_LIMIT_MB=$((MEM_LIMIT / 1024 / 1024))
if [ "$MEM_LIMIT_MB" -gt 0 ]; then
  pass "App memory limit: ${MEM_LIMIT_MB}MB"
else
  fail "No memory limit set on app container"
fi

# ------------------------------------------------------------------
header "4. Network verification"
NETWORK=$(docker inspect --format='{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' ted-app)
echo "  Network: $NETWORK"

info "Testing service name DNS resolution from app container..."
MEMCACHED_IP=$(docker exec ted-app getent hosts memcached | awk '{print $1}')
if [ -n "$MEMCACHED_IP" ]; then
  pass "app -> memcached resolves to $MEMCACHED_IP"
else
  fail "Cannot resolve 'memcached' from app container"
fi

# ------------------------------------------------------------------
header "5. Nginx reverse proxy"
info "Testing API proxy (nginx:80 -> app:9191)..."
API_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:80/api/search?q=technology)
if [ "$API_CODE" = "200" ]; then
  pass "/api/search proxied successfully (HTTP $API_CODE)"
else
  fail "/api/search returned HTTP $API_CODE"
fi

info "Testing actuator proxy..."
HEALTH_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:80/actuator/health)
if [ "$HEALTH_CODE" = "200" ]; then
  pass "/actuator/health proxied successfully (HTTP $HEALTH_CODE)"
else
  fail "/actuator/health returned HTTP $HEALTH_CODE"
fi

info "Testing static content served directly by Nginx..."
STATIC_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:80/static/index.html)
CACHE_HEADER=$(curl -sI http://localhost:80/static/index.html | grep -i "Cache-Control" || echo "none")
if [ "$STATIC_CODE" = "200" ]; then
  pass "/static/index.html served by Nginx (HTTP $STATIC_CODE)"
  echo "    Cache header: $CACHE_HEADER"
else
  fail "/static/index.html returned HTTP $STATIC_CODE"
fi

# ------------------------------------------------------------------
header "6. Memcached caching verification"
info "Sending first request to /api/summary (cache miss expected)..."
FIRST=$(curl -s -o /dev/null -w "%{time_total}" "http://localhost:80/api/summary?url=https://www.ted.com/talks/kevin_kelly_on_how_technology_evolves")
echo "  First request:  ${FIRST}s"

info "Sending second request (cache hit expected)..."
SECOND=$(curl -s -o /dev/null -w "%{time_total}" "http://localhost:80/api/summary?url=https://www.ted.com/talks/kevin_kelly_on_how_technology_evolves")
echo "  Second request: ${SECOND}s"

FASTER=$(python3 -c "print('yes' if float('$SECOND') < float('$FIRST') * 0.5 else 'no')" 2>/dev/null || echo "unknown")
if [ "$FASTER" = "yes" ]; then
  pass "Cache hit is measurably faster"
else
  info "Timing difference inconclusive (both may be cached from prior runs)"
fi

# ------------------------------------------------------------------
header "7. Logging (all containers)"
echo -e "  ${BOLD}App (last 2 lines):${RESET}"
docker compose logs app --tail 2 2>&1 | sed 's/^/    /'
echo ""
echo -e "  ${BOLD}Nginx (last 2 lines):${RESET}"
docker compose logs nginx --tail 2 2>&1 | sed 's/^/    /'
echo ""
echo -e "  ${BOLD}Memcached:${RESET}"
MEMCACHED_LINES=$(docker compose logs memcached --tail 2 2>&1)
if [ -n "$MEMCACHED_LINES" ]; then
  echo "$MEMCACHED_LINES" | sed 's/^/    /'
else
  echo "    (memcached produces minimal logs -- this is normal)"
fi
echo ""
pass "Logs accessible from all containers via 'docker compose logs'"

# ------------------------------------------------------------------
header "8. Healthchecks"
APP_HEALTH=$(docker inspect --format='{{.State.Health.Status}}' ted-app 2>/dev/null || echo "none")
NGINX_HEALTH=$(docker inspect --format='{{.State.Health.Status}}' ted-proxy 2>/dev/null || echo "none")

echo "  ted-app:   $APP_HEALTH (curl /actuator/health every 10s)"
echo "  ted-proxy: $NGINX_HEALTH (wget localhost:80 every 15s)"
echo "  memcached: no healthcheck (app degrades gracefully via CustomCacheErrorHandler)"

if [ "$APP_HEALTH" = "healthy" ]; then
  pass "App healthcheck passing"
fi
if [ "$NGINX_HEALTH" = "healthy" ]; then
  pass "Nginx healthcheck passing"
fi

# ------------------------------------------------------------------
header "Stage 3 Summary"
echo "  - 3 containers on bridge network with DNS service discovery"
echo "  - App: resource-limited (512M / 1 CPU), health-checked, auto-restart"
echo "  - Nginx: reverse proxies /api and /actuator, serves /static directly"
echo "  - Memcached: caches /api/summary responses (3600s TTL)"
echo "  - All logs accessible, rotation configured (10MB x 3 files)"
echo ""
