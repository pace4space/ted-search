# TED Search — CI/CD Bootcamp Project

A containerized Spring Boot app that searches TED Talks, wrapped in a production-style CI/CD pipeline that **provisions, tests, and tears down its own AWS infrastructure on every relevant push**.

The application itself is small. The interesting part is the system around it: a Jenkins multibranch pipeline that builds and pushes images, a Terraform layer that spins up ephemeral EC2 environments per build, and two scheduled jobs that watch over everything to make sure nothing is left running by accident.

> **Design theme.** Every safety mechanism in this project is independent of any single point of failure. If a Jenkins build is aborted mid-`terraform apply`, the cleanup cron job still finds and destroys the orphan — by reconstructing everything it needs from AWS tags alone. The system can lose its own memory and still recover.

---

## Quick Start (Local)

```bash
git clone <repo-url> ted-search && cd ted-search
docker compose -f docker-compose-local.yaml up -d --build
# wait ~30s for the app healthcheck, then:
open http://localhost:80
```

That gets you the full three-container stack (nginx → Spring Boot app → Memcached) on your laptop. No AWS account needed.

For the full AWS path (Terraform + Jenkins + ECR + EC2), see **[DEPLOYMENT.md](DEPLOYMENT.md)** — including the **costs & cleanup** section.

---

## Architecture at a Glance

```
                        :80                              :11211
  Client  ───────►  [ Nginx ]  ───────►  [ Spring Boot ]  ───────►  [ Memcached ]
                    ted-proxy            ted-app (:9191)            ted-memcached
                       │
                       ├── /static/*    served directly (30d cache)
                       ├── /api/*       proxied to app
                       └── /actuator/*  proxied to app
```

All three containers share a single Docker Compose bridge network where service names resolve as hostnames. In the AWS path, the same compose file runs on a Terraform-provisioned EC2 instance pulling images from ECR.

Three diagrams cover the system in detail:
- **Container topology** — what runs where, and which arrow is a cache hit vs miss
- **AWS infrastructure (per-build)** — VPC / subnet / SG / EC2 / ECR / S3 state file
- **CI/CD flow** — main vs `feature/*` paths, plus the two cron jobs as an independent timeline

> Diagrams are maintained in Lucidchart and exported as PNG. See [docs/diagrams/](docs/diagrams/) for the source links and rendered images.

---

## The Seven Stages

Each stage adds one capability and is documented in its own walkthrough.

### Stage 1 — Build & Containerize

A multi-stage `Dockerfile` produces two images from one build:

| Stage | Target | Purpose |
|-------|--------|---------|
| `build` | — | Maven build, produces `app.jar` |
| `ted-proxy` | nginx:alpine | Nginx with extracted static files |
| `ted-app` | eclipse-temurin:8-jre | JRE runtime with the JAR |

Decisions worth knowing:
- **Dependency caching** — `pom.xml` is copied before source so the `mvn dependency:go-offline` layer is reused across code changes
- **JRE not JDK** — runtime image is `eclipse-temurin:8-jre` (no compiler in production)
- **Static extraction** — Nginx copies static files from the build context, not from inside the JAR (simpler and equivalent for this app)

```bash
./demo/stage1-build.sh       # verify
```

### Stage 2 — Integration & Performance Testing

An 11-test suite validates a running deployment end-to-end (health checks, functional checks, performance baselines). A separate cache comparison script benchmarks `/api/summary` with and without Memcached.

The whole suite is portable: it runs against any environment via `TARGET_URL`, so the same code tests local Compose, ephemeral EC2, and CI integration runs.

```bash
./demo/stage2-tests.sh                       # local
TARGET_URL=http://<ec2-ip> ./tests/run-tests.sh   # remote
```

See **[tests/README.md](tests/README.md)** for test depth decisions and the cached-vs-uncached comparison workflow.

### Stage 3 — Multi-Container Compose Stack

Docker Compose orchestrates three services with healthchecks, memory/CPU limits, and structured logging. Two key decisions:

- **Memcached config via env vars** (not properties files) so the baked image stays environment-agnostic
- **`SPRING_CACHE_TYPE` intentionally unset** — `memcached-spring-boot-starter` registers its own `CacheManager` independently of Spring's `spring.cache.type`. Setting `NONE` would create a conflicting `NoOpCacheManager`

```bash
./demo/stage3-compose.sh     # verify
```

### Stage 4 — Terraform Infrastructure

Modular Terraform under [terraform/](terraform/) provisions a complete environment: VPC, public subnet, security group, IAM role with ECR pull permissions, EC2 instance, and CloudWatch log groups (managed under [terraform-shared/](terraform-shared/) since log groups are persistent across builds).

State lives in S3 (`s3://itai-guy-ted-search-bucket/`) with **native S3 lock files** (`use_lockfile = true`) — no DynamoDB needed since Terraform 1.10.

The same modules are used by both:
- The **permanent** environment (state key `terraform/itai/ted-search.tfstate`)
- Every **ephemeral CI environment** (state key `terraform/ci/ted-search-<BUILD>/terraform.tfstate`)

State isolation is purely a matter of which `-backend-config="key=..."` you init with.

### Stage 5 — Jenkins Multibranch Pipeline

A single [Jenkinsfile](Jenkinsfile) covers every branch:

```
Checkout → Build+Unit Tests → Build Docker Image → Integration Test
       → Push to ECR → Provision Test Env → Wait for Health
       → Remote Integration Tests → Archive Artifacts
```

Notable features:
- **Concurrent-build-safe** — every build gets a unique compose project name, container suffix, and host port (`HOST_PORT = 10000 + BUILD_NUMBER`)
- **Branch-aware tagging** — `main` builds get `latest` / `main-<BUILD>` / `<sha>`; feature branches get `feature-<name>` / `<branch-slug>-<BUILD>` / `<sha>`
- **`docker push --all-tags`** — one push per repo, not one push per tag
- **Slack notifications** on success and failure, with the failed stage name extracted automatically
- **GitLab webhook trigger** — runs on every push and merge request

### Stage 6 — Auto-Provisioned Test Environments

After ECR push, the pipeline can provision an actual EC2 environment, deploy the just-pushed image, and run remote integration tests against it. Provisioning is **opt-in by default**:

| Branch | Provisions test env? |
|--------|---------------------|
| `main` | Always |
| `feature/*` | Only if commit message contains `#test` |
| Anything else | Never |

Why opt-in: developers shouldn't pay for a test EC2 instance on every commit. Putting `#test` in the commit message is the explicit signal that the change is ready for an end-to-end check.

The naming convention is the keystone of the whole system. **Every resource is tagged with the build number**, and the EC2 instance carries it as `ted-search-test-<BUILD>`. This is what makes Stage 7 possible.

See **[STAGE-6-WALKTHROUGH.md](STAGE-6-WALKTHROUGH.md)** for the full walkthrough.

### Stage 7 — Environment Monitoring & Cleanup

Two scheduled Jenkins jobs run independently of the main pipeline:

| Job | Schedule | Purpose |
|-----|----------|---------|
| **Monitor** ([Jenkinsfile.monitor](Jenkinsfile.monitor)) | every 30 min | Reports active test environments and flags any older than 60 min |
| **Cleanup** ([Jenkinsfile.cleanup](Jenkinsfile.cleanup)) | every hour | Destroys environments older than `MAX_AGE_MINUTES` (default 60) and deletes their state files from S3 |

The cleanup job is the system's spine. Given only the AWS account, it can:
1. List EC2 instances tagged `Project=ted-search, Environment=test, ManagedBy=terraform`
2. Extract the build number from each `ted-search-test-<N>` name
3. Reconstruct the per-build tfvars and the S3 state key from that build number
4. Run `terraform init -reconfigure -backend-config="key=..."` and `terraform destroy`
5. Sweep stale state files in S3 that no longer have a matching EC2 instance

Jenkins doesn't have to remember anything between builds. Reality is rebuilt from AWS tags. **This is the self-healing property.**

See **[STAGE-7-WALKTHROUGH.md](STAGE-7-WALKTHROUGH.md)** for the discovery/cleanup logic in detail.

---

## What "Production-Style" Means Here

A separate doc, **[PIPELINE-IMPROVEMENTS.md](PIPELINE-IMPROVEMENTS.md)**, walks through six specific hardening passes done after the basic pipeline worked. Short version:

| # | Problem | Fix |
|---|---------|-----|
| 1 | Concurrent builds collided on hardcoded container names | Suffix container names with `BUILD_NUMBER`; tests target compose service names instead |
| 2 | Aborted builds could `terraform destroy` against the wrong state | Re-init backend with the correct key in `post { always }` before destroy |
| 3 | AWS account ID was hardcoded in tfvars | Derive it from the ECR registry URL credential |
| 4 | Each tag was pushed to ECR individually | Tag everything first, then `docker push --all-tags` once per repo |
| 5 | Resource names had a redundant prefix that broke cleanup pattern matching | Renamed `name_suffix` to `test-<BUILD>` to match the cleanup job |
| 6 | S3 backend had no state locking | `use_lockfile = true` (Terraform 1.10+ native S3 lock) |

Each one came from a real near-miss during the build. They are the deltas between "it works" and "it survives an aborted build at 2am."

---

## File Structure

```
ted-search/
├── Dockerfile                  # 3-stage build (build → ted-proxy → ted-app)
├── docker-compose.yaml         # CI compose file (used by Jenkins)
├── docker-compose-local.yaml   # Laptop-friendly compose file
├── nginx.conf                  # Reverse proxy + static serving
│
├── Jenkinsfile                 # Stages 1–6: build, test, push, provision
├── Jenkinsfile.monitor         # Stage 7: active-env reporter (every 30 min)
├── Jenkinsfile.cleanup         # Stage 7: orphan destroyer (every hour)
│
├── app/                        # Spring Boot source + pom.xml
│
├── tests/                      # Integration + cache comparison + remote tests
│   ├── run-tests.sh
│   ├── test-integration.py     # 11 end-to-end tests
│   ├── cache-comparison.py     # cached vs uncached benchmark
│   └── test-remote.py          # post-deploy infrastructure validation
│
├── terraform/                  # Per-build EC2 environment (modular)
│   └── modules/                # vpc, security, iam, ec2
│
├── terraform-shared/           # Persistent resources (CloudWatch log groups)
│
├── scripts/
│   ├── find-test-environments.sh  # Discovery for monitor + cleanup
│   ├── cleanup-environment.sh     # The destroy logic itself
│   └── push-ecr.sh
│
├── validation-tests/           # Standalone image/container validation
└── demo/                       # Per-stage verification scripts
```

---

## Performance Snapshot

Cache comparison on `/api/summary` (oEmbed lookup to ted.com):

| Metric | Uncached | Cached | Improvement |
|--------|----------|--------|-------------|
| Avg response (after first) | ~770ms | ~5ms | **~99%** |
| First request (cold) | ~3s | ~3s | — (cache miss) |

Memcached TTL is 3600s. The app's `CustomCacheErrorHandler` falls back to direct fetches if Memcached is unreachable, so the cache layer can fail without taking the app down.

---

## Where to Go Next

| If you want to… | Read |
|-----------------|------|
| Run it locally in 30 seconds | This file's Quick Start |
| Run the full AWS path from scratch | **[DEPLOYMENT.md](DEPLOYMENT.md)** |
| Understand the test suite | [tests/README.md](tests/README.md) |
| Understand auto-provisioning | [STAGE-6-WALKTHROUGH.md](STAGE-6-WALKTHROUGH.md) |
| Understand monitor + cleanup | [STAGE-7-WALKTHROUGH.md](STAGE-7-WALKTHROUGH.md) |
| Understand the hardening passes | [PIPELINE-IMPROVEMENTS.md](PIPELINE-IMPROVEMENTS.md) |
| See the Terraform layout | [terraform/README.md](terraform/README.md) |