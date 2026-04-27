# Terraform — ted-search Infrastructure

Provisions a single-instance AWS environment that runs the ted-search application
via Docker Compose on an EC2 instance, pulling images from ECR.

## Directory Structure

```
terraform/
├── main.tf                 # Root module — wires all child modules together + locals
├── variables.tf            # Root-level variable declarations
├── outputs.tf              # Root-level outputs (IP, SSH command, app URL)
├── provider.tf             # AWS provider configuration + default tags
├── backend.tf              # S3 remote state backend + required providers
├── terraform.tfvars        # Non-sensitive variable values (committed)
├── secrets.tfvars          # Sensitive values — deploy tokens (NOT committed)
├── apply.sh                # Wrapper script — auto-detects git branch + applies
├── destroy.sh              # Wrapper script — auto-detects git branch + destroys
│
└── modules/
    ├── vpc/                # VPC, public subnet, internet gateway, route table
    ├── security/           # Security groups: HTTP (port 80) + SSH (port 22)
    ├── iam/                # IAM role, ECR pull policy, CloudWatch logs policy, instance profile
    ├── ec2/                # EC2 instance + user_data.sh.tpl bootstrap script
    └── cloudwatch/         # CloudWatch log groups: app, nginx, memcached
```

## What Gets Created

| Resource | Name Pattern | Purpose |
|---|---|---|
| VPC | `ted-search-vpc-{suffix}` | Isolated network (`10.0.0.0/16`) |
| Public Subnet | `ted-search-public-{suffix}` | Single AZ subnet with auto-assign public IP |
| Internet Gateway | `ted-search-igw-{suffix}` | Internet access for the subnet |
| Route Table | `ted-search-rt-public-{suffix}` | `0.0.0.0/0` → IGW |
| Security Group (web) | `ted-search-web-sg-{suffix}` | Inbound HTTP :80 from anywhere |
| Security Group (ssh) | `ted-search-ssh-sg-{suffix}` | Inbound SSH :22 from allowed CIDRs only |
| IAM Role | `ted-search-ec2-{suffix}` | EC2 assume role with ECR pull + CloudWatch logs |
| Instance Profile | `ted-search-ec2-{suffix}` | Attached to the EC2 instance |
| EC2 Instance | `ted-search-{suffix}` | `t3a.micro` AL2023 — runs Docker Compose stack |
| CW Log Group | `/ted-search/{env}/app` | Application logs (7-day retention) |
| CW Log Group | `/ted-search/{env}/nginx` | Nginx logs (7-day retention) |
| CW Log Group | `/ted-search/{env}/memcached` | Memcached logs (7-day retention) |

## Prerequisites

- Terraform >= 1.0
- AWS CLI configured with credentials that can manage the resources above
- An existing EC2 key pair in the target region
- The S3 bucket `itai-guy-ted-search-bucket` must exist (for remote state)
- An ECR repository with pushed Docker images

## Configuration

### terraform.tfvars (committed — non-sensitive)

```hcl
region            = "ap-south-1"
name_suffix       = "test"
environment       = "dev"
instance_type     = "t3a.micro"
key_name          = "ted-search-ic"
ecr_repo_url      = "277207922209.dkr.ecr.ap-south-1.amazonaws.com/ted-search-project"
ecr_account_id    = "277207922209"
allowed_ssh_cidrs = ["77.125.0.91/32", "46.120.109.16/32"]
```

### secrets.tfvars (NOT committed — create manually)

```hcl
git_deploy_token = "<gitlab-deploy-token-name>"
git_deploy_value = "<gitlab-deploy-token-value>"
```

## Usage

### Initialize (first time or after module changes)

```bash
cd terraform/
terraform init
```

### Apply (recommended — uses wrapper script)

The wrapper script auto-detects the current git branch and passes it to Terraform:

```bash
./apply.sh              # interactive approval
./apply.sh -auto-approve  # skip approval prompt
```

### Apply (manual)

```bash
terraform apply \
  -var-file=terraform.tfvars \
  -var-file=secrets.tfvars \
  -var="git_branch=$(git rev-parse --abbrev-ref HEAD)"
```

### Destroy

```bash
./destroy.sh              # interactive approval
./destroy.sh -auto-approve  # skip approval prompt
```

### Plan (preview changes)

```bash
terraform plan \
  -var-file=terraform.tfvars \
  -var-file=secrets.tfvars \
  -var="git_branch=$(git rev-parse --abbrev-ref HEAD)"
```

## Outputs

| Output | Description |
|---|---|
| `instance_public_ip` | Public IP of the EC2 instance |
| `ssh_command` | Ready-to-paste SSH command |
| `app_url` | `http://<public-ip>` |

## EC2 Bootstrap (user_data)

On first boot the instance:
1. Installs Docker + Docker Compose plugin
2. Clones the GitLab repo (branch determined at apply time) using deploy token credentials
3. Authenticates to ECR
4. Pulls images and starts the stack with `docker compose up -d`

Logs: `/var/log/user-data.log` on the instance.

## Remote State

State is stored in S3:
- **Bucket:** `itai-guy-ted-search-bucket`
- **Key:** `terraform/itai/ted-search.tfstate`
- **Region:** `ap-south-1`
