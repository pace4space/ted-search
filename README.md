# TED Search -- CI/CD Bootcamp Project

A containerized Spring Boot application that searches TED Talks, demonstrating Docker multi-stage builds, reverse proxying with Nginx, and distributed caching with Memcached.

## Architecture

```
                        :80                              :11211
  Client  ------>  [ Nginx ]  ------>  [ Spring Boot ]  ------>  [ Memcached ]
                   ted-proxy           ted-app (:9191)           ted-memcached
                     |
                     |--- /static/*   served directly (30d cache)
                     |--- /api/*      proxied to app
                     |--- /actuator/* proxied to app
```

All three containers run on a single Docker Compose bridge network (`ted-network`) where service names resolve as hostnames.

## Quick Start

```bash
docker compose up -d --build
# Wait ~30s for the app healthcheck to pass, then:
open http://localhost:80
```

## Project Stages

### Stage 1: Build & Containerize

Multi-stage Dockerfile that produces two images from one build:

| Stage | Target | Purpose |
|-------|--------|---------|
| `build` | -- | Maven build, produces `app.jar` |
| `ted-proxy` | nginx:alpine | Nginx with static files extracted from source |
| `ted-app` | eclipse-temurin:8-jre | JRE runtime with the application JAR |

Key decisions:
- **Dependency caching**: `pom.xml` copied before source so `mvn dependency:go-offline` layer is reused across code changes
- **JRE not JDK**: Runtime image uses `eclipse-temurin:8-jre` (smaller, no compiler)
- **Static extraction**: Nginx stage copies static files from the build context (`src/main/resources/static/`), not from inside the JAR -- simpler than JAR extraction and equivalent since no Maven plugins process these files

```bash
# Verify Stage 1
./demo/stage1-build.sh
```

### Stage 2: Integration & Performance Testing

Test suite validates a running deployment end-to-end:

- **11 integration tests**: health checks, functional validation, performance baselines
- **Cache comparison**: 20-iteration benchmark of `/api/summary` with and without Memcached
- **Portable**: runs against any environment via `TARGET_URL` env var

```bash
# Verify Stage 2
./demo/stage2-tests.sh
```

See [tests/README.md](tests/README.md) for test depth decisions and cache comparison workflow.

### Stage 3: Multi-Container Compose Stack

Docker Compose orchestrates three services:

| Service | Image | Config Highlights |
|---------|-------|-------------------|
| `app` | Built from Dockerfile (`ted-app` stage) | 512M memory / 1 CPU limit, healthcheck on `/actuator/health`, restart always |
| `memcached` | `memcached:alpine` | 64MB memory (`-m 64`), restart always |
| `nginx` | Built from Dockerfile (`ted-proxy` stage) | Port 80 exposed, depends on app health, wget-based healthcheck |

Key decisions:
- **Memcached config via env vars** (not properties files) so the baked-in image stays environment-agnostic
- **`SPRING_CACHE_TYPE` intentionally not set** -- `memcached-spring-boot-starter` registers its own CacheManager independently of Spring's `spring.cache.type`. Setting `NONE` would create a conflicting `NoOpCacheManager`
- **Logging**: all services use `json-file` driver with 10MB rotation (3 files max), accessible via `docker compose logs`
- **Graceful degradation**: `CustomCacheErrorHandler` lets the app keep running if Memcached goes down

```bash
# Verify Stage 3
./demo/stage3-compose.sh
```

## File Structure

```
ted-search/
|-- Dockerfile                  # 3-stage build (build -> ted-proxy -> ted-app)
|-- docker-compose.yaml         # 3-service stack (app, memcached, nginx)
|-- nginx.conf                  # Reverse proxy + static serving config
|-- app/
|   |-- pom.xml                 # Maven dependencies (Spring Boot 2.1.1, memcached-starter 1.3.1)
|   |-- application-docker.properties  # Production config (port, metrics)
|   +-- src/main/
|       |-- java/.../           # Spring Boot app (@EnableCaching, @Cacheable)
|       +-- resources/
|           |-- static/         # Frontend (index.html, js/app.js)
|           +-- ted[1-7].xml    # TED talk dataset (~2.4MB)
|-- tests/
|   |-- run-tests.sh            # Test orchestrator
|   |-- test-integration.py     # 11-test suite
|   |-- cache-comparison.py     # Cached vs uncached benchmark
|   +-- README.md               # Test depth decisions
|-- validation-tests/
|   |-- validate-jar.sh         # JAR existence + integrity
|   |-- validate-image-size.sh  # Image size under 500MB
|   +-- validate-health.sh      # Standalone container health
+-- demo/
    |-- stage1-build.sh         # Build & containerize verification
    |-- stage2-tests.sh         # Integration test verification
    +-- stage3-compose.sh       # Multi-container verification
```

## Performance Results

Cache comparison on `/api/summary` (oEmbed lookup to ted.com):

| Metric | Uncached | Cached | Improvement |
|--------|----------|--------|-------------|
| Avg response (after first) | ~770ms | ~5ms | **~99%** |
| First request (cold) | ~3s | ~3s | -- (cache miss) |

Memcached TTL is 3600s (1 hour). The app's `CustomCacheErrorHandler` falls back to direct fetches if Memcached is unreachable.
