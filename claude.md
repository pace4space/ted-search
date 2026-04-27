# CLAUDE.md — TED Search Part 2: CI/CD Pipeline (Stages 5–8)

## Project Context

TED Search is a search engine for TED Talks. Part 1 is complete and running. You are now implementing Part 2: the CI/CD pipeline, auto-provisioned test environments, monitoring/cleanup, and documentation.

### What Already Exists (Part 1 — Do Not Modify Unless Stated)

- **Docker image in ECR**: Multi-stage build, app on port 9191, image under 500 MB
- **docker-compose.yml**: Three services — `app`, `nginx`, `memcached` on a user-defined bridge network
  - App: Spring Boot JAR, env vars for Memcached config, healthcheck via `curl -f http://localhost:9191/actuator/health`
  - Nginx: Reverse proxy to app, serves static files directly with caching headers
  - Memcached: `memcached:alpine`, connected on port 11211
- **Terraform module (Stage 4)**: Provisions VPC, subnet, IGW, route tables, security groups, EC2 (t3a.micro), IAM role+instance profile (ECR pull + CloudWatch), key pair. Parameterized with variables for name suffix, environment tag, etc. State stored in shared S3 bucket
- **Integration test suite (Stage 2)**: Health checks, functional tests, performance tests. Single entry-point script, configurable target URL (env var or CLI arg), machine-readable output (exit codes + summary). Includes a cache comparison scenario with committed baseline numbers
- **Shared infrastructure (Stage 0)**: ECR repo, S3 bucket (versioning enabled) for Terraform state, Jenkins server on EC2, GitLab repo

### Team & Environment

- **Engineers**: `itai`, `guy`
- **AWS account**: Single shared account, one engineer is account holder, the other is IAM user
- **Terraform state bucket**: Shared S3 bucket with path-based separation — `itai/` and `guy/` prefixes
- **Git**: GitLab (multi-branch pipeline source)
- **Jenkins**: Long-lived EC2 instance from Stage 0, reused across all stages
- **Notifications**: Slack (webhook URL stored as Jenkins credential — setup will be provided separately)
- **Required tags on all AWS resources**: `Project`, `Stage`, `Owner`, `Environment`
- **Naming convention**: Hyphen-separated (`-`). Example: `ted-search-test-42` for ephemeral env from build #42

### Naming Convention Detail

- **Shared/permanent resources**: `ted-search-<resource>` (e.g., `ted-search-ecr`, `ted-search-jenkins`, `ted-search-tfstate`)
- **Ephemeral test environments (Stage 6)**: `ted-search-test-<build-number>` — the cleanup job in Stage 7 pattern-matches on the `ted-search-test-` prefix to find disposable environments
- This distinction between permanent and ephemeral is critical — the cleanup job must never touch shared resources

---

## Stage 5: CI Pipeline

### Goal

Build a multi-branch Jenkins pipeline that produces a tested, traceable Docker image in ECR on every commit.

### Jenkinsfile Structure

Create a `Jenkinsfile` at the repo root with these stages in order:

1. **Checkout** — SCM checkout
2. **Build + Unit Tests** — `mvn verify` (must pass before image build)
3. **Build Docker Image** — Build from the existing multi-stage Dockerfile
4. **Integration Test** — Start the full stack with `docker compose` on the Jenkins EC2, run the Stage 2 test suite against it, tear the stack down regardless of result
5. **Push to ECR** — Only if integration tests pass
6. **Archive Artifacts** — `archiveArtifacts` for JAR, test reports, and relevant logs

### Tagging Strategy (Stage 5 Only — Extended in Stage 6)

| Branch     | Tags applied on successful build                    |
|------------|------------------------------------------------------|
| `main`     | `latest`, `main-<build-number>`, `<git-sha>`        |
| `feature/*`| `<branch>-<build-number>`, `<git-sha>`               |

- `latest` is **only** applied to successful `main` builds — feature branches never push `latest`

### Credentials & Security

- Every sensitive value (AWS credentials, registry URL, Slack webhook) must come from Jenkins credentials store
- Nothing hardcoded in the Jenkinsfile
- Store ECR registry URL as a pipeline-level `environment` variable, not hardcoded per stage

### Cleanup & Post Actions

```groovy
post {
    always {
        cleanWs()
        sh 'docker compose down -v || true'
    }
}
```

- Workspace is cleaned in every case: success, failure, abort
- Docker Compose stack is torn down even if the integration test stage fails

### Notifications

- Slack notifications on both success and failure
- Every notification must include: branch name, build number, duration, and failure summary (if failed)
- Use `slackSend` step with webhook URL from Jenkins credentials
- Slack message configuration will be provided separately — leave a clearly marked placeholder in the Jenkinsfile for the Slack send step with a comment like `// SLACK CONFIG: paste Slack setup here`

### Implementation Notes

- "Jenkins build artifact handling" means `archiveArtifacts` in the Jenkinsfile — do NOT integrate JFrog Artifactory, Nexus, or any external artifact repository
- The integration-test-before-push stage catches broken images before they reach ECR or Stage 6 infrastructure
- Configure the Jenkins job as a **multi-branch pipeline** pointing at the GitLab repo

### ⛔ STOP — Stage 5 Validation Checkpoint

Before moving to Stage 6, verify every item:

- [ ] Multi-branch Jenkins job exists and triggers on push to any branch
- [ ] `mvn verify` runs and unit tests pass before Docker image build
- [ ] Docker image builds successfully
- [ ] Integration tests run against the containerized stack on Jenkins EC2 (full docker compose up → test → docker compose down)
- [ ] Image is pushed to ECR only after integration tests pass
- [ ] Tagging is correct: `main` gets `latest` + `main-<build-number>` + `<sha>`; feature branches get `<branch>-<build-number>` + `<sha>` only
- [ ] All secrets come from Jenkins credentials — zero hardcoded values
- [ ] JAR, test reports, and logs are archived as Jenkins build artifacts (`archiveArtifacts`)
- [ ] Workspace + docker compose cleaned up in `post { always { ... } }` on success, failure, and abort
- [ ] Slack notifications fire on success and failure with branch, build number, duration, and failure details
- [ ] Run a build on `main` and a build on a feature branch — both complete correctly with proper tags

---

## Stage 6: Auto-Provisioned Test Environments

### Goal

Extend the pipeline so `main` always deploys a test environment, and feature branches opt in via `#test` in the commit message.

### Branch Logic

```groovy
when {
    anyOf {
        branch 'main'
        expression { env.GIT_COMMIT_MSG.contains('#test') }
    }
}
```

- `main`: every build deploys a full test environment — no opt-in needed
- `feature/*`: same flow, but only when the commit message contains `#test`

### Extended Tagging Strategy (Full Picture — Stage 5 + Stage 6)

| Branch      | Tags pushed on successful build                                   |
|-------------|---------------------------------------------------------------------|
| `main`      | `latest`, `main-latest`, `main-<build-number>`, `<git-sha>`       |
| `feature/*` | `feature-<name>`, `<branch>-<build-number>`, `<git-sha>`          |

- Only `main` builds touch `latest` and `main-latest`
- Feature builds are fully namespaced so concurrent branches cannot stomp on each other
- Update the Stage 5 tagging logic to add `main-latest` for main builds and `feature-<name>` for feature builds

### Test Environment Provisioning

- **Reuse the Stage 4 Terraform module as-is** — do NOT modify the module. Only pass a different `tfvars` file per build
- Each environment gets a unique name: `ted-search-test-<build-number>`
- Terraform state isolation: use a per-build S3 key (e.g., `test-envs/build-<build-number>/terraform.tfstate`) — no cross-build state collisions

### Health Check & Readiness

Before running tests, wait for the environment to become healthy:

1. EC2 system status check passes
2. EC2 instance status check passes
3. App `/actuator/health` returns HTTP 200

- Implement retry logic with a configurable timeout
- If the environment does not become healthy, fail the build with a clear error message

### Timeout

- Put a **30-minute hard timeout** on the provisioning stage itself:

```groovy
stage('Provision') {
    options {
        timeout(time: 30, unit: 'MINUTES')
    }
    // ...
}
```

- If exceeded, the build fails and cleanup still runs

### Deployment

- Deploy the app via `docker compose` (either through `user_data` in the Terraform module or via SSH after provisioning)
- The `docker-compose.yml` must reference the ECR image URL (not `build:`) for EC2 deployment

### Test Execution

- Run the Stage 2 integration test suite against the test environment's public IP
- Use the same configurable target URL mechanism from Stage 2

### Cleanup

```groovy
post {
    always {
        sh 'terraform destroy -auto-approve -var-file=build-${BUILD_NUMBER}.tfvars || true'
        // also clean up tfvars file, docker resources, etc.
    }
}
```

- `terraform destroy` runs on **both** success and failure paths — no resource leaks
- Concurrent builds on different branches must not conflict (unique names + isolated state)

### Implementation Notes

- If your Stage 4 module was parameterized correctly, you do NOT modify it here — you only pass a different tfvars file
- Use `post { always { ... } }` to guarantee `terraform destroy` runs, even on abort
- Good name convention: `ted-search-test-<build-number>` so the cleanup job in Stage 7 can pattern-match it

### ⛔ STOP — Stage 6 Validation Checkpoint

Before moving to Stage 7, verify every item:

- [ ] `main` branch: every build deploys a test environment automatically (no `#test` needed)
- [ ] `feature/*` branches: test environment only deploys when commit message contains `#test`
- [ ] `feature/*` branches without `#test`: pipeline runs Stage 5 steps (build, test, push) but skips environment provisioning
- [ ] Tagging is correct per the full table: `main` gets `latest` + `main-latest` + `main-<build-number>` + `<sha>`; feature gets `feature-<name>` + `<branch>-<build-number>` + `<sha>`
- [ ] Each test environment has a unique name: `ted-search-test-<build-number>`
- [ ] Terraform state is isolated per build (separate S3 keys under `test-envs/`)
- [ ] Stage 4 Terraform module is used unmodified — only tfvars differ
- [ ] Health check waits for EC2 status checks + `/actuator/health` before running tests
- [ ] Health check fails gracefully with clear error if environment doesn't come up
- [ ] 30-minute timeout exists on the provisioning stage
- [ ] Integration tests run against the test environment and results are captured
- [ ] `terraform destroy` runs in `post { always }` — verified on both success and failure
- [ ] Run two concurrent builds on different branches — they do not conflict
- [ ] No resource leaks: after build completes (pass or fail), the test environment is fully destroyed

---

## Stage 7: Environment Monitoring & Cleanup

### Goal

Scheduled Jenkins jobs that monitor active test environments and clean up stale ones — without ever touching shared infrastructure.

### Job 1: Monitoring (Cron — Every 30 Minutes)

- List all active test environments by filtering on tags and the `ted-search-test-` naming prefix
- For each environment, compute age from creation timestamp
- Report: name, age, status
- Output summary to console log and Slack

### Job 2: Cleanup (Cron — Every Hour)

- Identify test environments older than 1 hour
- Terminate EC2 instances and clean up associated resources (volumes, EIPs)
- Log every action taken
- Write a cleanup summary as a Jenkins build artifact (`archiveArtifacts`)

### Safety Checks — Critical

The cleanup job must implement these protections:

1. **Tag verification before deletion** — require the `ted-search-test-` prefix or equivalent tag before any delete action
2. **Explicit allow-list of deletable tags** — anything not matching is skipped
3. **Hard-coded protected list** that includes at minimum:
   - Jenkins server instance
   - ECR repository
   - Terraform state S3 bucket
   - IAM users and roles for `itai` and `guy`
4. **Fail closed** — if in doubt about whether a resource is safe to delete, refuse to delete it and log the skip

### Implementation Notes

- Use the same `ted-search-test-<build-number>` naming convention from Stage 6 — the cleanup job becomes a simple tag/name filter
- Exercise the cleanup logic in a **safe mode first** (e.g., on a feature branch, log-only/dry-run mode) before scheduling it against real resources
- Both jobs should be Jenkins pipeline jobs (not freestyle) for consistency and auditability
- Use AWS CLI or SDK to list/filter/terminate resources

### ⛔ STOP — Stage 7 Validation Checkpoint

Before moving to Stage 8, verify every item:

- [ ] Monitoring job runs every 30 minutes and correctly lists all active `ted-search-test-*` environments
- [ ] Monitoring job reports name, age, and status for each environment
- [ ] Cleanup job runs every hour
- [ ] Cleanup job correctly identifies and terminates environments older than 1 hour
- [ ] Cleanup job logs every action taken and writes a summary as a Jenkins build artifact
- [ ] Safety: cleanup job refuses to touch shared resources (Jenkins, ECR, S3 bucket, IAM)
- [ ] Safety: tag verification is enforced — only `ted-search-test-*` prefixed resources are eligible
- [ ] Safety: hard-coded protected list exists and is checked before every delete
- [ ] Safety: unknown or ambiguous resources are skipped (fail closed), not deleted
- [ ] Test the cleanup job in dry-run/log-only mode first to verify it targets the right resources
- [ ] Manually create a test environment, wait for it to age past 1 hour, and confirm the cleanup job removes it
- [ ] Confirm that shared infrastructure survives multiple cleanup job runs unharmed

---

## Stage 8: Documentation & Handover

### Goal

Produce documentation that a new engineer could use to understand, run, and extend the project without asking questions.

### Required Deliverables

1. **Architecture diagrams** — container topology, AWS infrastructure, CI/CD flow
   - Format: Mermaid, draw.io, or clear ASCII — does not need to be fancy
2. **Top-level README** — how to run the project from scratch
3. **Deployment guide** — covers both paths:
   - Local: Docker Compose
   - AWS: Terraform + Jenkins
4. **Test suite documentation** — how to run tests and interpret results
5. **Costs & cleanup section** in the deployment guide — so future engineers don't accidentally leave resources running

### Process

- Divide writing between `itai` and `guy`
- Each engineer reviews the other's sections for consistency
- Both reviews must be completed before declaring Stage 8 done

### ⛔ STOP — Stage 8 Validation Checkpoint

- [ ] Architecture diagrams exist for: container topology, AWS infrastructure, CI/CD pipeline flow
- [ ] Top-level README explains how to run the project from scratch (clone → run)
- [ ] Deployment guide covers local (Docker Compose) and AWS (Terraform + Jenkins) paths
- [ ] Deployment guide includes a costs & cleanup section
- [ ] Test documentation explains how to run the suite and interpret results
- [ ] Both engineers have reviewed each other's sections
- [ ] A hypothetical new engineer could follow the docs end-to-end without asking questions

---

## General Rules

### Branching Strategy

```
main                          — Production-ready code
feature/stage-X-description   — Feature branches
bugfix/issue-description      — Bug fixes
```

### Required Tags on All AWS Resources

Every resource created must have these tags:

- `Project`: `ted-search`
- `Stage`: The stage number (e.g., `5`, `6`, `7`)
- `Owner`: `itai` or `guy`
- `Environment`: `shared` for permanent resources, `test` for ephemeral environments

### Security

- Never commit AWS credentials
- Use IAM roles for EC2 instances (instance profiles, not access keys)
- Security groups: only open required ports
- All secrets in Jenkins credentials store

### Terraform State

- Shared S3 bucket with path separation: `itai/` and `guy/` prefixes for personal state
- Stage 6 ephemeral environments use `test-envs/build-<build-number>/terraform.tfstate` keys
- Bucket has versioning enabled

### Key Reminders

- The Stage 2 integration test suite is your primary verification tool — reuse it everywhere (Jenkins EC2 in Stage 5, test environments in Stage 6)
- The test suite target URL is configurable — just point it at the right endpoint
- `docker-compose.yml` uses `build:` locally but must use ECR image URLs for EC2 deployments
- The app healthcheck is always `curl -f http://localhost:9191/actuator/health`
- Memcached env vars on the app service: `MEMCACHED_CACHE_SERVERS=memcached:11211`, `MEMCACHED_CACHE_MODE=static`, `MEMCACHED_CACHE_EXPIRATIONS=3600`, plus `SPRING_CACHE_TYPE` set to the appropriate value for the memcached-spring-boot-starter
