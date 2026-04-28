#!/bin/bash
set -ex

exec > /var/log/user-data.log 2>&1

# ── Install Docker ──────────────────────────────────────────────
dnf update -y
dnf install -y docker git
systemctl enable docker
systemctl start docker

# ── Install Docker Compose plugin ───────────────────────────────
mkdir -p /usr/local/lib/docker/cli-plugins
COMPOSE_VERSION=$(curl -s https://api.github.com/repos/docker/compose/releases/latest | grep '"tag_name"' | head -1 | cut -d'"' -f4)
curl -SL "https://github.com/docker/compose/releases/download/$${COMPOSE_VERSION}/docker-compose-linux-x86_64" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

# ── Clone the application repo from GitLab ─────────────────────
git clone -b ${git_branch} ${git_repo_url} /opt/ted-search
cd /opt/ted-search

# ── Authenticate to ECR ─────────────────────────────────────────
aws ecr get-login-password --region ${region} \
  | docker login --username AWS --password-stdin ${ecr_account_id}.dkr.ecr.${region}.amazonaws.com

# ── Pull images and start the stack ─────────────────────────────
export ECR_REPO=${ecr_repo_url}
export PROXY_REPO=${proxy_ecr_repo_url}
export BUILD_NUMBER=${image_tag}
%{ if image_tag != "" }
docker pull $ECR_REPO:app-${image_tag}
docker tag  $ECR_REPO:app-${image_tag} $ECR_REPO:app
docker pull $PROXY_REPO:proxy-${image_tag}
docker tag  $PROXY_REPO:proxy-${image_tag} $PROXY_REPO:proxy
%{ else }
docker compose -f docker-compose.yaml pull
%{ endif }
docker compose -f docker-compose.yaml up -d
