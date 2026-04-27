# Pipeline Improvements — Stage 6 Hardening

Changes applied to Jenkinsfile, docker-compose.yaml, and terraform/backend.tf.

## 1. Container name concurrency fix

**Problem:** Hardcoded `container_name` values in docker-compose.yaml (`ted-app`, `ted-proxy`, `ted-memcached`) bypass Docker Compose project-based namespacing. Two concurrent builds on the same Jenkins host would collide on container names.

**Fix:** Container names now use a `CONTAINER_SUFFIX` variable: `ted-app-${CONTAINER_SUFFIX:-default}`. The Jenkinsfile sets `CONTAINER_SUFFIX = "${BUILD_NUMBER}"` in the pipeline environment block, giving each build unique containers (e.g., `ted-app-42`, `ted-app-43`). On EC2 deployments where the variable is unset, the `:-default` fallback keeps names stable.

The health check was updated to inspect `ted-app-${CONTAINER_SUFFIX}` instead of the hardcoded `ted-app`. The integration test `TARGET_URL` was changed from `http://ted-proxy:80` to `http://nginx:80` (compose service name), decoupling tests from container naming entirely.

**Files:** `docker-compose.yaml`, `Jenkinsfile` (environment block, health check, integration test)

## 2. Terraform destroy state safety

**Problem:** The cleanup block ran `terraform destroy` without re-initializing the backend. If the build was aborted during or before `terraform init`, the `.terraform/` directory could point at the permanent environment's state key (`terraform/itai/ted-search.tfstate`), causing destroy to target the wrong infrastructure.

**Fix:** The `post { always }` cleanup now re-runs `terraform init -reconfigure -backend-config="key=..."` with the build-specific state key before executing destroy. This guarantees destroy always targets the correct ephemeral state regardless of what happened earlier in the build.

**Files:** `Jenkinsfile` (post-always block)

## 3. Hardcoded AWS account ID removed

**Problem:** `ecr_account_id = "277207922209"` was hardcoded in the generated tfvars. If the account changes or someone forks the project, this silently breaks.

**Fix:** The account ID is now derived from the ECR registry URL credential: `env.ECR_REGISTRY.split('\\.')[0]`. Since ECR URLs follow the format `<account-id>.dkr.ecr.<region>.amazonaws.com`, splitting on `.` and taking the first element always gives the correct account ID.

**Files:** `Jenkinsfile` (Provision Test Environment stage)

## 4. ECR push efficiency

**Problem:** Each image tag was pushed individually — up to 8 separate `docker push` commands for a main build. Each push re-negotiates with ECR even though the layers are identical.

**Fix:** All tags are applied first, then a single `docker push --all-tags` replaces all individual pushes. A cleanup line (`docker rmi` of stale ECR-prefixed tags) runs before tagging to prevent `--all-tags` from accidentally pushing leftover tags from previous builds on the same Jenkins host.

**Files:** `Jenkinsfile` (Push to ECR stage)

## 5. Naming convention aligned

**Problem:** `name_suffix` was set to `"tedsearch-test-${BUILD_NUMBER}"`, producing resource names like `ted-search-tedsearch-test-42` (redundant prefix). This also mismatched the Stage 7 cleanup job's `ted-search-test-*` pattern.

**Fix:** Changed to `"test-${BUILD_NUMBER}"`, producing clean names like `ted-search-test-42` that match the cleanup pattern.

**Files:** `Jenkinsfile` (Provision Test Environment stage)

## 6. S3 native state locking

**Problem:** The S3 backend had no state locking. Concurrent `terraform apply` runs against the same state (e.g., the permanent environment) could corrupt state.

**Fix:** Added `use_lockfile = true` to the S3 backend configuration. This uses Terraform's native S3 lock file mechanism (available since Terraform 1.10) which writes a `.tflock` file alongside the state — no DynamoDB table required.

**Files:** `terraform/backend.tf`
