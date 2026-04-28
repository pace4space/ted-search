# Stage 7: Environment Monitoring & Cleanup — Walkthrough

## What This Stage Does

Stage 7 adds two scheduled Jenkins jobs that run independently of the main pipeline:

1. **Monitor** (every 30 min) — discovers active test environments, reports their age and status
2. **Cleanup** (every hour) — destroys any test environment older than 1 hour

These are the safety net for Stage 6. If a build is aborted, Jenkins crashes, or `terraform destroy` fails silently, orphaned AWS resources keep running (and costing money). Stage 7 catches and cleans them.

---

## How It Builds on Earlier Stages

```
Stage 4: Terraform
  └─ terraform/ (modular: vpc, security, iam, ec2, cloudwatch)
     Stage 7's cleanup reuses these modules to run terraform destroy.
     It reconstructs the per-build tfvars and state key from the
     build number embedded in the EC2 Name tag.

Stage 6: Auto-Provisioned Test Environments
  └─ Naming convention: name_suffix = "test-<BUILD_NUMBER>"
     All resources tagged: Project=ted-search, Environment=test, ManagedBy=terraform
     State at: s3://.../terraform/ci/ted-search-<N>/terraform.tfstate
     Stage 7 uses these exact patterns to find and destroy orphans.
```

Key insight: Stage 6 designed its naming convention to be machine-parseable. Stage 7 exploits that. The `test-<N>` suffix in every resource name lets the cleanup job extract the build number and reconstruct everything needed for `terraform destroy`.

---

## Architecture: Two Standalone Jenkins Jobs

These are **not** stages in the multibranch pipeline. They are separate Pipeline jobs with their own Jenkinsfiles, running on a cron schedule. They don't trigger on git pushes — they trigger on time.

```
┌──────────────────────────────────────────────────────┐
│           Jenkins Dashboard                           │
│                                                       │
│  ted-search-mbp (multibranch)     ← Stages 1-6       │
│    ├── main                                           │
│    ├── feature/1.6-itai                               │
│    └── feature/1.7-itai                               │
│                                                       │
│  ted-search-monitor (pipeline)    ← Stage 7, new     │
│    └── cron: every 30 min                             │
│                                                       │
│  ted-search-cleanup (pipeline)    ← Stage 7, new     │
│    └── cron: every hour                               │
│    └── param: DRY_RUN (boolean)                       │
└──────────────────────────────────────────────────────┘
```

---

## The Monitor Job

### Pipeline Flow (Jenkinsfile.monitor)

```
┌──────────┐   ┌──────────────────────────┐
│ Checkout │──>│ Discover Test Environments│──> Archive report
│          │   │                           │    + Slack if orphans found
│ get repo │   │ find-test-environments.sh │
│ (scripts)│   │ mode: report             │
└──────────┘   └──────────────────────────┘
```

Simple: checkout the repo (to get the scripts), run discovery, report.

### What the Discovery Script Does (scripts/find-test-environments.sh)

The script queries AWS for EC2 instances matching three tag filters:

```bash
aws ec2 describe-instances --filters \
    "Name=tag:Project,Values=ted-search" \
    "Name=tag:Environment,Values=test" \
    "Name=tag:ManagedBy,Values=terraform" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down"
```

For each instance found, it:
1. **Validates the name** matches `ted-search-test-<digits>` — anything else is skipped
2. **Computes age** from `LaunchTime` (ISO 8601 → epoch seconds → delta)
3. **Classifies status**:
   - `OK` — under 30 minutes (probably an active build)
   - `WARNING` — 30-60 minutes (getting old)
   - `ORPHANED` — over 60 minutes (cleanup candidate)

Output in `report` mode looks like:
```
============================================
TED Search Test Environment Report
Time: 2026-04-28 14:30:00 UTC
Region: ap-south-1
============================================

NAME                           INSTANCE ID            STATE      AGE        PUBLIC IP        STATUS
──────────────────────────────────────────────────────────────────────────────────────────────────────
ted-search-test-42             i-0abc123def456        running    2h 15m     3.6.100.42       ORPHANED
ted-search-test-45             i-0def789abc012        running    25m        3.6.100.45       OK

Total test environments: 2
```

The script has a second mode — `orphans <minutes>` — which outputs only the build numbers of instances older than the threshold, one per line. This is what the cleanup job consumes.

### Slack Notifications

| Situation | Slack | Color |
|-----------|-------|-------|
| Orphaned environments found | Warning with full report | Yellow |
| Active environments, all OK | Info message | Green |
| No environments at all | No notification (reduce noise) | — |
| Script failed | Error alert with build link | Red |

---

## The Cleanup Job

### Pipeline Flow (Jenkinsfile.cleanup)

```
┌──────────┐   ┌──────────────────┐   ┌──────────────────────┐   ┌───────────────────┐
│ Checkout │──>│ Discover Orphans  │──>│ Cleanup Environments  │──>│ Cleanup Stale     │
│          │   │                   │   │                       │   │ State Files        │
│ get repo │   │ find-test-envs.sh │   │ For each orphan:      │   │                   │
│ + TF code│   │ mode: orphans 60  │   │  cleanup-env.sh <N>   │   │ S3 keys without   │
│          │   │                   │   │  (TF or AWS CLI)      │   │ matching EC2       │
└──────────┘   └──────────────────┘   └──────────────────────┘   └───────────────────┘
                     │                                                      │
                     │ if none found,                               only runs if
                     │ skip remaining stages                        DRY_RUN=false
                                                                           │
                                                              ┌────────────▼────────────┐
                                                              │ post { always }          │
                                                              │ archiveArtifacts         │
                                                              │ Slack summary            │
                                                              │ cleanWs()               │
                                                              └─────────────────────────┘
```

### How cleanup-environment.sh Works (the heart of Stage 7)

Called once per orphaned build number. Two-phase design: try the clean way first, fall back to brute force.

#### Phase 1: Terraform Destroy (primary)

```
Build #42 found as orphan
        │
        ▼
Check S3 for state file
s3://itai-guy-ted-search-bucket/terraform/ci/ted-search-42/terraform.tfstate
        │
        ├── Found? ──────────────────────────────────────────┐
        │                                                     │
        ▼                                                     ▼
Reconstruct tfvars:                                    Skip to Phase 2
  name_suffix    = "test-42"                           (AWS CLI fallback)
  environment    = "test"
  image_tag      = "42"
  ... (all other values are constants)
        │
        ▼
terraform state rm module.cloudwatch
  (detach shared log groups from state — see "CloudWatch Caveat" below)
        │
        ▼
terraform init -reconfigure -backend-config="key=terraform/ci/ted-search-42/..."
terraform destroy -auto-approve
        │
        ▼
Delete S3 state file (cleanup after ourselves)
```

**Why reconstruct the tfvars?** Terraform destroy needs valid variable values to generate its plan. The actual values of most variables don't affect what gets destroyed (that's determined by the state file), but Terraform won't run without them. The cleanup script reconstructs them from known constants plus the build number.

**Why remove CloudWatch from state first?** The three CloudWatch log groups (`/ted-search/test/app`, `/ted-search/test/nginx`, `/ted-search/test/memcached`) are named WITHOUT a build number — they're shared across all test builds. If `terraform destroy` tries to delete them, it would affect other running test environments. The `terraform state rm module.cloudwatch` command detaches them from this build's state without deleting the actual log groups. They have 7-day retention and self-expire.

#### Phase 2: AWS CLI Fallback

If the state file is missing (someone deleted it, or it was never created), the script falls back to direct AWS CLI commands. Resources must be deleted in reverse dependency order:

```
1.  Terminate EC2 instance          (aws ec2 terminate-instances)
2.  Wait for termination            (aws ec2 wait instance-terminated)
3.  Delete IAM role policies        (aws iam delete-role-policy × 2)
4.  Remove role from profile        (aws iam remove-role-from-instance-profile)
5.  Delete instance profile         (aws iam delete-instance-profile)
6.  Delete IAM role                 (aws iam delete-role)
7.  Delete security groups          (aws ec2 delete-security-group × 2)
8.  Disassociate route table        (aws ec2 disassociate-route-table)
9.  Delete route table              (aws ec2 delete-route-table)
10. Detach internet gateway         (aws ec2 detach-internet-gateway)
11. Delete internet gateway         (aws ec2 delete-internet-gateway)
12. Delete subnet                   (aws ec2 delete-subnet)
13. Delete VPC                      (aws ec2 delete-vpc)
14. Delete S3 state file            (aws s3 rm)
```

Each resource is found by its Name tag pattern (e.g., `ted-search-vpc-test-42`). Each step has `|| true` to continue even if a step fails — partial cleanup is better than none.

**Why this order matters**: You can't delete a VPC that still has subnets. You can't delete a subnet that still has EC2 instances. You can't delete a security group attached to a running instance. The order above respects all AWS dependency constraints.

### The DRY_RUN Parameter

The cleanup job has a `DRY_RUN` boolean parameter (default: false). When true:
- Discovery still runs (read-only AWS API calls)
- The cleanup script logs what it **would** do but doesn't execute any destructive commands
- Stale state file cleanup is skipped entirely

Use this for testing the cleanup logic before letting it touch real resources.

### Stale State File Cleanup

After the main cleanup loop, the pipeline scans S3 for orphaned state files:

```
s3://itai-guy-ted-search-bucket/terraform/ci/
  ├── ted-search-42/terraform.tfstate   ← does build 42's EC2 still exist?
  ├── ted-search-43/terraform.tfstate   ← does build 43's EC2 still exist?
  └── ted-search-50/terraform.tfstate   ← does build 50's EC2 still exist?
```

For each state file, it checks if a matching EC2 instance exists. If not, the state file is stale (the resources were already cleaned up) and can be safely deleted. This prevents state file accumulation over time.

---

## Safety — 5 Layers of Protection

The cleanup job is designed to **refuse to delete** rather than guess.

| Layer | What it checks | Where |
|-------|---------------|-------|
| 1. Tag filter | Only queries `Project=ted-search` + `Environment=test` + `ManagedBy=terraform` | find-test-environments.sh:10-13 |
| 2. Name regex | Only acts on names matching `ted-search-test-<digits>` — skips anything else | find-test-environments.sh:91 |
| 3. Build number validation | Must be a positive integer: `[[ "$BUILD_NUM" =~ ^[0-9]+$ ]]` | cleanup-environment.sh:25 |
| 4. State key path check | Must contain `/ci/` — never touches permanent state at `terraform/itai/` | cleanup-environment.sh:30 |
| 5. Age threshold | Only targets environments older than 60 minutes — active builds are safe | find-test-environments.sh mode `orphans 60` |

### What's Protected and Why

| Resource | Protection mechanism |
|----------|---------------------|
| Jenkins EC2 server | Not tagged `Environment=test`; name doesn't match `ted-search-test-\d+` |
| ECR repository | Different AWS resource type; never queried by cleanup |
| S3 state bucket | Script only deletes objects under `terraform/ci/`, never the bucket itself |
| Permanent dev environment | Tagged `Environment=dev` (not `test`); name is `ted-search-test` (no `-\d+` suffix) |
| IAM users | Different resource type from IAM roles; never queried |
| Active builds (<60 min) | Age threshold excludes them; pipeline-level timeout is 60 min |

---

## File Map

```
ted-search/
├── Jenkinsfile                  ← Stage 6 multibranch pipeline (unchanged)
├── Jenkinsfile.monitor          ← NEW: monitoring pipeline job
├── Jenkinsfile.cleanup          ← NEW: cleanup pipeline job
│
├── scripts/
│   ├── push-ecr.sh              ← existing (unchanged)
│   ├── find-test-environments.sh  ← NEW: shared discovery logic
│   └── cleanup-environment.sh     ← NEW: per-build destroy logic
│
└── terraform/                   ← unchanged, reused by cleanup for terraform destroy
    ├── backend.tf               ← S3 bucket name used by cleanup to find state files
    ├── main.tf                  ← modules wiring (cleanup reconstructs tfvars to match)
    └── modules/
        ├── ec2/main.tf          ← Name tag pattern: ted-search-${var.name_suffix}
        └── cloudwatch/main.tf   ← Shared log group names (no build number)
```

---

## Jenkins Setup (One-Time)

Both jobs are created as **Pipeline** type (not Multibranch Pipeline):

### ted-search-monitor
1. Jenkins → New Item → `ted-search-monitor` → Pipeline
2. Pipeline section:
   - Definition: Pipeline script from SCM
   - SCM: Git → same GitLab repo URL + credentials
   - Branch: `*/main`
   - Script Path: `Jenkinsfile.monitor`
3. Save → Build Now (first run registers the cron trigger)

### ted-search-cleanup
1. Jenkins → New Item → `ted-search-cleanup` → Pipeline
2. Pipeline section:
   - Definition: Pipeline script from SCM
   - SCM: Git → same GitLab repo URL + credentials
   - Branch: `*/main`
   - Script Path: `Jenkinsfile.cleanup`
3. Save → Build Now (first run registers the cron trigger + DRY_RUN parameter)
4. Subsequent runs: "Build with Parameters" → DRY_RUN checkbox appears

### Cron Syntax

```
H/30 * * * *    ← monitor: every 30 minutes (H adds jitter to avoid thundering herd)
H * * * *       ← cleanup: every hour
```

The `H` (hash) is a Jenkins-specific feature. Instead of all jobs firing at minute 0 or minute 30, Jenkins hashes the job name to pick a stable but distributed minute. This prevents resource spikes when many cron jobs exist.

---

## Credentials Required

| Credential ID | Type | Used by | Purpose |
|---------------|------|---------|---------|
| `ecr-registry-url` | Secret text | Cleanup | Reconstruct ECR repo URL for tfvars |
| `git_deploy_token` | Secret text | Cleanup | `TF_VAR_git_deploy_token` for terraform |
| `git_deploy_value` | Secret text | Cleanup | `TF_VAR_git_deploy_value` for terraform |

The monitor job needs NO credentials — it only reads via AWS CLI (which uses the EC2 instance role).

---

## Failure Scenarios

| Scenario | What happens |
|----------|-------------|
| No orphans found | Discovery returns empty, cleanup stages are skipped, no Slack |
| Terraform destroy succeeds | Resources deleted, state file cleaned, success logged |
| Terraform state missing | Falls back to AWS CLI, deletes resources by Name tag in dependency order |
| Terraform destroy partially fails | Falls through to AWS CLI fallback for remaining resources |
| CloudWatch log groups shared | Removed from state before destroy — never touched |
| AWS CLI can't delete a resource (dependency) | `\|\| true` continues to next step, logged |
| Cleanup job itself fails | Slack error alert, archived report shows what was attempted |
| Two cleanup runs overlap | S3 backend locking (`use_lockfile = true`) prevents concurrent terraform operations |
| DRY_RUN enabled | All actions logged but nothing destroyed, no state files deleted |

---

## Testing Checklist

1. **Trigger monitor manually** → verify it reports "No active test environments" (or lists current ones)
2. **Create an orphan**: push with `#test` on a feature branch, then abort the build after EC2 is up
3. **Trigger monitor again** → verify it detects the orphan and sends Slack warning
4. **Trigger cleanup with DRY_RUN=true** → verify it identifies the correct build number, logs what it would do
5. **Trigger cleanup with DRY_RUN=false** → verify resources destroyed, Slack summary sent
6. **Verify protected resources** → Jenkins EC2, ECR repo, S3 bucket, dev environment all untouched
7. **Trigger monitor one more time** → verify "No active test environments"