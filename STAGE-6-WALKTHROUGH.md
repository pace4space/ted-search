# Stage 6: Auto-Provisioned Test Environments — Walkthrough

## What This Stage Does

Stage 6 extends the Jenkins pipeline so that every qualifying build automatically:
1. Spins up a **real AWS environment** (VPC, security groups, IAM role, EC2 instance)
2. Deploys the app onto that EC2 via Docker Compose
3. Runs the same integration tests from Stage 2 against it
4. **Tears everything down** — regardless of pass or fail

The key idea: test against real infrastructure, not just local Docker containers, and never leave orphaned resources behind.

---

## How It Builds on Earlier Stages

```
Stage 2: Integration Tests
  └─ tests/run-tests.sh, test-integration.py, cache-comparison.py
     These run against TARGET_URL. In Stage 2 that was localhost.
     In Stage 6, TARGET_URL becomes an EC2 public IP. Same tests, real infra.

Stage 4: Terraform
  └─ terraform/ (modules: vpc, security, iam, ec2, cloudwatch)
     The modules were built to be parameterized via name_suffix.
     Stage 6 reuses them as-is (one small addition: image_tag variable).
     Each CI build passes a unique name_suffix so resources don't collide.

Stage 5: Jenkins Multibranch Pipeline
  └─ Jenkinsfile (checkout, build, local integration test, ECR push)
     Stage 6 adds new stages AFTER the ECR push.
     The existing pipeline is untouched — Stage 6 is purely additive.
```

---

## The Pipeline — Stage by Stage

### Stages 1-4: Unchanged from Stage 5

```
┌─────────────┐   ┌────────────────────┐   ┌────────────────────┐   ┌──────────────────┐
│  Checkout    │──>│ Build + Unit Tests │──>│ Build Docker Image │──>│ Integration Test  │
│             │   │                    │   │                    │   │ (local, Docker)   │
│ + capture   │   │ mvnw verify        │   │ app: build-<N>     │   │ docker compose up │
│   commit msg│   │                    │   │ proxy: proxy-<N>   │   │ python tests      │
│ + set gate  │   │                    │   │                    │   │ compose down       │
└─────────────┘   └────────────────────┘   └────────────────────┘   └──────────────────┘
         │
         │  env.DEPLOY_TEST_ENV = 'true' or 'false'
         │  (main branch → always true, feature/* → only if commit msg has #test)
```

**What changed in these stages:**
- **Checkout** now captures `GIT_COMMIT_MSG` and computes `DEPLOY_TEST_ENV` (the gate flag) and `FEATURE_NAME`
- **Build Docker Image** now tags the proxy as `proxy-<BUILD_NUMBER>` instead of just `proxy` (needed for concurrent safety)
- Everything else is identical to Stage 5

### Stage 5: Push to ECR (Updated Tag Strategy)

```
┌─────────────────────────────────────────────────────────────────┐
│ Push to ECR                                                     │
│                                                                 │
│ App image tags:                                                 │
│   main   → latest, main-latest, main-<N>, <sha>                │
│   feature→ feature-<name>, <branch-slug>-<N>, <sha>            │
│   other  → <branch-slug>-<N>, <sha>                            │
│                                                                 │
│ + Always push:                                                  │
│   app-<N>    (build-specific, for EC2 to pull)                  │
│   proxy-<N>  (build-specific, for EC2 to pull)                  │
└─────────────────────────────────────────────────────────────────┘
```

**Why `app-<N>` and `proxy-<N>`?** The EC2 instance needs to pull the exact images from this build. If two builds run concurrently and both push `:app`, one stomps the other. Build-numbered tags are unique and safe.

**Why push the proxy at all?** Before Stage 6, only the app image was pushed to ECR. But the EC2's `docker-compose.yaml` expects both `${ECR_REPO}:app` and `${ECR_REPO}:proxy`. If the proxy image hasn't changed, ECR deduplicates at the layer level — the push is essentially a no-op (just updates the tag pointer).

### Stages 6-8: NEW — The Test Environment Flow

These stages only run when `DEPLOY_TEST_ENV == 'true'`.

```
┌────────────────────────────┐   ┌──────────────────┐   ┌─────────────────────────┐
│ Provision Test Environment │──>│ Wait for Health   │──>│ Remote Integration Tests│
│                            │   │                   │   │                         │
│ 30-minute timeout          │   │ EC2 status checks │   │ python:3-slim container │
│ terraform init + apply     │   │ + /actuator/health│   │ TARGET_URL=http://<ip>  │
│ capture IP + instance ID   │   │ 20 retries × 30s  │   │ tests/run-tests.sh      │
└────────────────────────────┘   └──────────────────┘   └─────────────────────────┘
                                                                     │
                                                        ┌────────────▼────────────┐
                                                        │ post { always { } }     │
                                                        │ terraform destroy        │
                                                        │ docker compose down      │
                                                        │ cleanWs()               │
                                                        └─────────────────────────┘
```

---

## Deep Dive: Each New Component

### 1. The Deploy Gate (Jenkinsfile lines 35-37)

```groovy
env.GIT_COMMIT_MSG = sh(returnStdout: true, script: 'git log -1 --format=%B').trim()
env.DEPLOY_TEST_ENV = (env.BRANCH_NAME == 'main' || env.GIT_COMMIT_MSG.contains('#test')) ? 'true' : 'false'
```

| Branch    | Commit message      | Result               |
|-----------|---------------------|----------------------|
| main      | anything            | provisions           |
| feature/* | "fix login #test"   | provisions           |
| feature/* | "fix login"         | skips (normal build) |
| dev       | "update docs #test" | provisions           |
| dev       | "update docs"       | skips                |

Each new stage uses `when { expression { env.DEPLOY_TEST_ENV == 'true' } }` so they're cleanly skipped without noise.

### 2. Secrets via TF_VAR_ Environment Variables (Jenkinsfile lines 24-25)

```groovy
TF_VAR_git_deploy_token = credentials('git_deploy_token')
TF_VAR_git_deploy_value = credentials('git_deploy_value')
```

Terraform automatically reads environment variables prefixed with `TF_VAR_` and maps them to input variables. So `TF_VAR_git_deploy_token` sets `var.git_deploy_token` in Terraform.

This replaces the `secrets.tfvars` file approach. The credentials live in Jenkins' encrypted credential store — never written to disk in the workspace, never visible in logs (Jenkins masks them).

**Setup required (one-time, already done):** Jenkins Dashboard → Manage Jenkins → Credentials → Add two "Secret text" entries with IDs `git_deploy_token` and `git_deploy_value`.

### 3. Provision Test Environment (Jenkinsfile lines 141-195)

This is where the magic happens. Three operations:

#### a) Generate per-build tfvars

```groovy
writeFile file: "terraform/ci-${env.BUILD_NUMBER}.tfvars", text: """\
region         = "ap-south-1"
name_suffix    = "tedsearch-test-${env.BUILD_NUMBER}"
environment    = "test"
instance_type  = "t3a.micro"
key_name       = "ted-search-ic"
ecr_repo_url   = "${env.ECR_REGISTRY}/${env.IMAGE_NAME}"
ecr_account_id = "277207922209"
image_tag      = "${env.BUILD_NUMBER}"
git_branch     = "${env.BRANCH_NAME}"
allowed_ssh_cidrs = []
"""
```

**`name_suffix = "tedsearch-test-<N>"`** — this drives ALL resource names in the Terraform modules. Build #42 creates: `ted-search-tedsearch-test-42` (EC2), VPC, subnets, security groups, IAM roles — all uniquely named. Two concurrent builds get completely separate infrastructure.

**`image_tag = "${env.BUILD_NUMBER}"`** — tells the EC2's user_data which build-specific images to pull from ECR (e.g., `app-42`, `proxy-42`).

#### b) Terraform init with isolated state

```groovy
terraform init -reconfigure \
    -backend-config="key=terraform/ci/ted-search-${BUILD_NUMBER}/terraform.tfstate"
```

The `backend.tf` file has a hardcoded S3 key (`terraform/itai/ted-search.tfstate`), which is the state for your manual/permanent environment. The `-backend-config` flag **overrides** that key at init time.

Result: each build stores its state at a unique S3 path:
```
s3://itai-guy-ted-search-bucket/
  terraform/itai/ted-search.tfstate          ← your permanent environment
  terraform/ci/ted-search-42/terraform.tfstate  ← build #42
  terraform/ci/ted-search-43/terraform.tfstate  ← build #43 (can run concurrently)
```

`-reconfigure` tells Terraform "don't ask, just switch to this backend config" — essential for non-interactive CI.

#### c) Terraform apply + capture outputs

```groovy
terraform apply -auto-approve -var-file="ci-${env.BUILD_NUMBER}.tfvars"

env.TEST_INSTANCE_IP = sh(script: "terraform output -raw instance_public_ip", returnStdout: true).trim()
env.TEST_INSTANCE_ID = sh(script: "terraform output -raw instance_id", returnStdout: true).trim()
```

`-auto-approve` skips the interactive "yes" prompt. The IP and instance ID are captured for subsequent stages.

**30-minute timeout** is set at the stage level via `options { timeout(time: 30, unit: 'MINUTES') }`. If Terraform hangs (provider issues, AWS throttling, etc.), the stage fails and cleanup still runs.

### 4. What Happens on the EC2 (user_data.sh.tpl)

When Terraform creates the EC2 instance, the user_data script runs automatically on first boot:

```bash
# 1. Install Docker + Compose plugin
dnf install -y docker git
# ... compose plugin install ...

# 2. Clone the repo (gets docker-compose.yaml)
git clone -b <branch> <repo-url> /opt/ted-search
cd /opt/ted-search

# 3. Authenticate to ECR
aws ecr get-login-password --region ap-south-1 | docker login --username AWS --password-stdin <ecr-url>

# 4. Pull THIS BUILD's specific images
docker pull $ECR_REPO:app-42       # not :app — that could be any build
docker tag  $ECR_REPO:app-42 $ECR_REPO:app    # re-tag so compose finds it as :app
docker pull $ECR_REPO:proxy-42
docker tag  $ECR_REPO:proxy-42 $ECR_REPO:proxy

# 5. Start the stack
docker compose -f docker-compose.yaml up -d
```

**The re-tagging trick**: `docker-compose.yaml` expects `${ECR_REPO}:app` and `${ECR_REPO}:proxy`. Rather than changing the compose file per build, we pull the build-specific tag and alias it locally. Compose then finds the images already present and starts without pulling.

**Backwards compatibility**: when `image_tag` is empty (manual Terraform use from Stage 4), the `%{ else }` branch runs the old behavior: `docker compose pull` which pulls whatever `:app`/`:proxy` tags exist in ECR.

### 5. Wait for Health (Jenkinsfile lines 197-254)

Two sequential checks, each with 20 retries at 30-second intervals (up to 10 minutes):

**EC2 status checks** (AWS-level):
```bash
aws ec2 describe-instance-status \
    --instance-ids <id> \
    --query 'InstanceStatuses[0].[SystemStatus.Status,InstanceStatus.Status]'
# Looking for: "ok    ok"
```
This confirms the instance's underlying hardware and OS are healthy. Must pass before the instance is usable.

**App health check** (application-level):
```bash
curl -s -o /dev/null -w '%{http_code}' http://<ip>/actuator/health
# Looking for: 200
```
This hits nginx (port 80) → which proxies to the Spring Boot app (port 9191) → which reports health via `/actuator/health`. A 200 means the full stack (nginx + app + memcached) is up.

**Why both?** EC2 status checks can pass while the app is still booting (user_data installing Docker, pulling images, starting compose). The app health check can't succeed until the full stack is running. Together they give clear diagnostics — is it an AWS problem or an app problem?

### 6. Remote Integration Tests (Jenkinsfile lines 256-273)

```groovy
docker.image('python:3-slim').inside("-e HOME=/tmp") {
    sh """
        pip install --user requests -q
        TARGET_URL=http://${env.TEST_INSTANCE_IP} bash tests/run-tests.sh
    """
}
```

**Same tests as the local Integration Test stage**, but:

| Aspect | Local (Stage 2/5) | Remote (Stage 6) |
|--------|-------------------|-------------------|
| Target | `http://ted-proxy:80` (Docker network) | `http://<ec2-ip>` (public internet) |
| Network | `--network ${COMPOSE_PROJECT}_ted-network` | No special network (public IP) |
| What it tests | Docker containers on Jenkins host | Full AWS infra + Docker on EC2 |

The tests are in `tests/run-tests.sh` which delegates to `test-integration.py` and `cache-comparison.py`. They use the `TARGET_URL` environment variable, so they're infrastructure-agnostic.

**Why `python:3-slim` container?** The Jenkins agent (a Docker container itself) doesn't have Python installed. Rather than installing it, we spin up a lightweight Python container just for the test run.

### 7. Cleanup — Guaranteed Destruction (Jenkinsfile lines 292-306)

```groovy
post {
    always {
        script {
            if (env.DEPLOY_TEST_ENV == 'true') {
                sh """
                    cd terraform && \
                    terraform destroy -auto-approve \
                        -var-file="ci-${env.BUILD_NUMBER}.tfvars" || true
                """
            }
            // ... docker compose down, cleanWs() ...
        }
    }
}
```

`post { always { } }` runs **no matter what** — success, failure, timeout, even if someone aborts the build. This is the safety net that prevents resource leaks.

**Why `|| true`?** If provisioning failed halfway (or never ran), `terraform destroy` might error. The `|| true` ensures cleanup continues even if destroy itself fails. The partially-created resources are still in the state file, so Terraform will destroy what it can.

**Order matters:**
1. `terraform destroy` — tear down AWS resources
2. `docker compose down -v` — clean up local containers from the local integration test
3. `cleanWs()` — wipe the workspace (including the `.terraform/` directory and tfvars files)

---

## File Map — What Goes Where

```
ted-search/
├── Jenkinsfile                          ← The pipeline (all stages)
│
├── docker-compose.yaml                  ← Used by BOTH local integration test
│                                          AND by EC2 (user_data clones repo)
│                                          Expects ${ECR_REPO}:app and :proxy
│
├── tests/
│   ├── run-tests.sh                     ← Entry point, uses $TARGET_URL
│   ├── test-integration.py              ← API endpoint tests
│   └── cache-comparison.py              ← Memcached caching validation
│
└── terraform/
    ├── backend.tf                       ← S3 backend (key overridden per build)
    ├── provider.tf                      ← AWS provider config
    ├── main.tf                          ← Wires modules together
    ├── variables.tf                     ← Root variables (includes image_tag)
    ├── outputs.tf                       ← instance_public_ip, instance_id, etc.
    ├── terraform.tfvars                 ← Your personal/permanent env values
    ├── secrets.tfvars                   ← Local-only (CI uses Jenkins credentials)
    │
    └── modules/
        ├── vpc/                         ← VPC + subnet + IGW + route table
        ├── security/                    ← Security groups (web + SSH)
        ├── iam/                         ← Instance profile + role (ECR access)
        ├── ec2/
        │   ├── main.tf                  ← EC2 instance resource
        │   ├── variables.tf             ← Includes image_tag
        │   ├── outputs.tf               ← instance_id, public_ip
        │   └── user_data.sh.tpl         ← Bootstrap script (Docker, ECR, compose)
        └── cloudwatch/                  ← Monitoring alarms
```

### What Stage 6 Added/Changed (vs Stage 5)

| File | Change | Why |
|------|--------|-----|
| `Jenkinsfile` | Added 3 new stages + updated tags + gate logic + cleanup | Core pipeline extension |
| `terraform/variables.tf` | Added `image_tag` variable | Pass build number to EC2 module |
| `terraform/main.tf` | Pass `image_tag` to ec2 module | Wire the variable through |
| `terraform/outputs.tf` | Added `instance_id` output | Needed for EC2 status checks |
| `terraform/modules/ec2/variables.tf` | Added `image_tag` variable | Accept build-specific tag |
| `terraform/modules/ec2/main.tf` | Pass `image_tag` to templatefile | Make it available in user_data |
| `terraform/modules/ec2/user_data.sh.tpl` | Conditional pull logic | Pull build-specific images for CI, generic for manual |

### What Was NOT Changed

- `terraform/modules/vpc/` — untouched
- `terraform/modules/security/` — untouched
- `terraform/modules/iam/` — untouched
- `terraform/modules/cloudwatch/` — untouched
- `terraform/backend.tf` — hardcoded key stays, overridden at runtime
- `docker-compose.yaml` — untouched (still expects `:app` and `:proxy`)
- `tests/*` — untouched (already parameterized via `$TARGET_URL`)

---

## Concurrency: How Two Builds Don't Collide

If build #42 (main) and build #43 (feature/login) run simultaneously:

| Resource | Build #42 | Build #43 |
|----------|-----------|-----------|
| TF state key | `.../ci/ted-search-42/terraform.tfstate` | `.../ci/ted-search-43/terraform.tfstate` |
| name_suffix | `tedsearch-test-42` | `tedsearch-test-43` |
| EC2 name | `ted-search-tedsearch-test-42` | `ted-search-tedsearch-test-43` |
| VPC, SGs, IAM | All suffixed with `-42` | All suffixed with `-43` |
| ECR app tag | `app-42` | `app-43` |
| ECR proxy tag | `proxy-42` | `proxy-43` |
| tfvars file | `terraform/ci-42.tfvars` | `terraform/ci-43.tfvars` |

Every dimension is isolated by build number. They share the same ECR repo and S3 bucket, but never the same keys or tags.

---

## ECR Tag Strategy (Stages 5+6 Combined)

| Branch | Tags pushed | Purpose |
|--------|-------------|---------|
| main | `latest` | "current production" pointer |
| main | `main-latest` | Explicit main pointer (distinguishable from feature `latest`) |
| main | `main-<build-number>` | Audit trail, rollback |
| main | `<sha>` | Git-traceable |
| feature/* | `feature-<name>` | Per-feature pointer (e.g., `feature-login`) |
| feature/* | `<branch-slug>-<build-number>` | Audit trail |
| feature/* | `<sha>` | Git-traceable |
| any | `app-<build-number>` | EC2 deployment (concurrent-safe) |
| any | `proxy-<build-number>` | EC2 deployment (concurrent-safe) |

Only main touches `latest` and `main-latest`. Feature branches are fully namespaced.

**ECR tag mutability** must be set to MUTABLE for mutable tags (`latest`, `main-latest`, `feature-<name>`) to be overwritable:
```bash
aws ecr put-image-tag-mutability --repository-name ted-search-project --image-tag-mutability MUTABLE --region ap-south-1
```

---

## Infrastructure Prerequisite: Terraform in Jenkins

Jenkins runs as a Docker container. The host EC2 has Terraform installed at `/usr/bin/terraform`. To make it available inside the Jenkins container, the host's `docker-compose.yaml` mounts the binary:

```yaml
volumes:
  - "/var/run/docker.sock:/var/run/docker.sock"
  - "/home/ubuntu/jenkins:/var/jenkins_home"
  - "/usr/bin/terraform:/usr/bin/terraform:ro"    # ← added for Stage 6
```

This works because Terraform is a statically-linked Go binary with no shared library dependencies. The `:ro` flag makes it read-only inside the container.

---

## Failure Scenarios

| Scenario | What happens |
|----------|-------------|
| Build fails at Unit Tests | DEPLOY_TEST_ENV never evaluated for stages, no AWS resources created |
| ECR push fails | Provision stage never runs, no AWS resources created |
| Terraform apply fails halfway | `post { always }` runs `terraform destroy` on whatever was created |
| EC2 boots but app doesn't start | "Wait for Health" fails after 10 min, destroy runs |
| Remote tests fail | Results captured, destroy runs |
| Build aborted by user | `post { always }` still triggers, destroy runs |
| Terraform destroy itself fails | `|| true` prevents cascade, resources may need manual cleanup (Stage 7 pattern-matches these) |
| Entire build exceeds 60 min | Pipeline-level timeout kills it, `post { always }` runs |
| Provisioning exceeds 30 min | Stage-level timeout kills it, pipeline `post { always }` runs |
