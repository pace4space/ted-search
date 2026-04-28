# Deployment Guide

Two paths: local-only (Docker Compose, 2 minutes) and full AWS (Terraform + Jenkins, 30–60 minutes first time).

---

## Path 1: Local (Docker Compose)

### Prerequisites
- Docker Engine 20.10+
- Docker Compose v2
- ~2GB free RAM (512M app + 64M Memcached + Nginx)

### Steps

```bash
git clone <repo-url> ted-search && cd ted-search
docker compose -f docker-compose-local.yaml up -d --build
```

Wait ~30 seconds for the Spring Boot healthcheck to pass, then open http://localhost:80.

### Verify

```bash
# Check all three containers are healthy
docker compose -f docker-compose-local.yaml ps

# Run integration tests against the local stack
TARGET_URL=http://localhost:80 bash tests/run-tests.sh

# Run the cache comparison (see tests/README.md for the full before/after workflow)
TARGET_URL=http://localhost:80 python3 tests/cache-comparison.py
```

### Tear down

```bash
docker compose -f docker-compose-local.yaml down -v
```

No cloud resources, no costs. Everything is local.

---

## Path 2: AWS (Terraform + Jenkins)

This is the production-style path. Jenkins builds and pushes images to ECR, Terraform provisions an EC2 instance that pulls and runs them.

### Prerequisites

| Resource | Purpose | How to create |
|----------|---------|---------------|
| AWS account | Everything | — |
| S3 bucket | Terraform state | `aws s3 mb s3://<your-bucket> --region ap-south-1` |
| ECR repositories (x2) | App + proxy images | `aws ecr create-repository --repository-name ted-search-project` and `ted-search-proxy` |
| EC2 key pair | SSH into provisioned instances | AWS Console → EC2 → Key Pairs |
| Jenkins server | Runs the pipeline | Docker container on an EC2 instance (see below) |
| GitLab repo | Source code + webhook trigger | Push this repo to GitLab |
| Slack webhook (optional) | Build notifications | Slack → Apps → Incoming Webhooks |

### Jenkins Setup

Jenkins runs as a Docker container on a long-lived EC2 instance. That instance needs:

- **IAM instance profile** with permissions for: EC2 (create/describe/terminate), ECR (push/pull), S3 (state read/write), STS (get-caller-identity)
- **Docker socket** mounted into the Jenkins container (`-v /var/run/docker.sock:/var/run/docker.sock`)
- **`--network host`** so Jenkins can reach the EC2 metadata endpoint for IAM credentials
- **AWS CLI** installed inside the container
- **Terraform** installed inside the container

Jenkins credentials to configure:

| Credential ID | Type | Value |
|---------------|------|-------|
| `ecr-registry-url` | Secret text | `<account-id>.dkr.ecr.ap-south-1.amazonaws.com` |
| `git_deploy_token` | Secret text | GitLab deploy token username |
| `git_deploy_value` | Secret text | GitLab deploy token password |

Jenkins jobs to create:

| Job | Type | Config |
|-----|------|--------|
| `ted-search-mbp` | Multibranch Pipeline | Git source: your GitLab repo, Jenkinsfile path: `Jenkinsfile` |
| `ted-search-monitor` | Pipeline | Git source: same repo, script path: `Jenkinsfile.monitor` |
| `ted-search-cleanup` | Pipeline | Git source: same repo, script path: `Jenkinsfile.cleanup` |

The monitor and cleanup jobs run on cron schedules defined in their Jenkinsfiles (every 30 min and every hour respectively). They are not triggered by git pushes.

### Terraform — Manual Apply (outside Jenkins)

For a one-off deployment without Jenkins (e.g., the permanent/dev environment):

```bash
cd terraform

# Create your tfvars file
cat > my.tfvars <<'EOF'
region         = "ap-south-1"
name_suffix    = "itai"
environment    = "dev"
instance_type  = "t3a.micro"
key_name       = "ted-search-ic"
ecr_repo_url       = "<account-id>.dkr.ecr.ap-south-1.amazonaws.com/ted-search-project"
proxy_ecr_repo_url = "<account-id>.dkr.ecr.ap-south-1.amazonaws.com/ted-search-proxy"
ecr_account_id = "<account-id>"
allowed_ssh_cidrs = ["<your-ip>/32"]
EOF

# Init with your state key
terraform init -backend-config="key=terraform/itai/ted-search.tfstate"

# Apply
terraform apply -var-file=my.tfvars
```

Terraform outputs the instance public IP. The EC2 user_data script pulls images from ECR and runs docker-compose automatically — give it 2-3 minutes after apply, then check `http://<ip>/actuator/health`.

### Terraform — CI Apply (what Jenkins does)

Jenkins generates a unique tfvars per build and inits with a per-build state key:

```
State key:  terraform/ci/ted-search-<BUILD_NUMBER>/terraform.tfstate
Name suffix: test-<BUILD_NUMBER>
```

This is what gives each build its own isolated infrastructure. The cleanup job finds orphans by scanning EC2 tags and reconstructing this naming convention.

### Verify the AWS deployment

```bash
# From your laptop (or any machine with Python 3 + requests)
TARGET_URL=http://<instance-ip> bash tests/run-tests.sh

# Remote-specific tests (validates the deployment itself, not just the app)
TARGET_URL=http://<instance-ip> EXPECTED_BUILD_NUMBER=<N> python3 tests/test-remote.py
```

---

## Costs & Cleanup

### What runs and what it costs

| Resource | Cost | When it runs |
|----------|------|-------------|
| Jenkins EC2 (`t3a.micro`) | ~$6.50/month | Always on |
| Test environment EC2 (`t3a.micro`) | ~$0.009/hour | Created per build, destroyed after ~1 hour |
| ECR storage | ~$0.10/GB/month | Grows with images |
| S3 (state files) | ~$0.023/GB/month | Negligible |
| Data transfer | ~$0.09/GB out | Negligible for this project |

A full day of active development (10 builds with test environments) costs roughly **$0.10** in ephemeral EC2 time. The Jenkins host is the main ongoing cost.

### How to not leave things running

**Automated** (this is what Stage 7 does):
- Monitor job checks every 30 minutes, flags orphans in Slack
- Cleanup job destroys any test env older than 60 minutes
- Stale S3 state files are swept when their EC2 instance no longer exists

**Manual — destroy a specific test environment:**
```bash
cd terraform
terraform init -reconfigure -backend-config="key=terraform/ci/ted-search-<N>/terraform.tfstate"
terraform destroy -var-file="ci-<N>.tfvars"
```

**Manual — destroy the permanent environment:**
```bash
cd terraform
terraform init -reconfigure -backend-config="key=terraform/itai/ted-search.tfstate"
terraform destroy -var-file=terraform.tfvars
```

**Nuclear option — find and kill everything:**
```bash
# See what's running
bash scripts/find-test-environments.sh report

# Destroy all orphans (uses the cleanup script directly)
for build in $(bash scripts/find-test-environments.sh orphans 0); do
    bash scripts/cleanup-environment.sh "$build" false
done
```

### Before you walk away

1. Check `bash scripts/find-test-environments.sh report` — are any test environments still running?
2. Decide if you want the permanent environment up or down
3. The Jenkins EC2 host itself is **not managed by this Terraform** — stop or terminate it manually in the AWS Console if you're done for good
4. ECR images accumulate — set a lifecycle policy or periodically `aws ecr batch-delete-image`

The cleanup cron will catch forgotten test environments, but it can't stop the Jenkins host or delete ECR images. Those are your responsibility.