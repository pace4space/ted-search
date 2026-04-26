#!/bin/bash
set -ex

exec > /var/log/user-data.log 2>&1

# ── Install Docker ──────────────────────────────────────────────
dnf update -y
dnf install -y docker
systemctl enable docker
systemctl start docker

# ── Install Docker Compose plugin ───────────────────────────────
mkdir -p /usr/local/lib/docker/cli-plugins
COMPOSE_VERSION=$(curl -s https://api.github.com/repos/docker/compose/releases/latest | grep '"tag_name"' | head -1 | cut -d'"' -f4)
curl -SL "https://github.com/docker/compose/releases/download/$${COMPOSE_VERSION}/docker-compose-linux-x86_64" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

# ── Authenticate to ECR ─────────────────────────────────────────
aws ecr get-login-password --region ${region} \
  | docker login --username AWS --password-stdin ${ecr_account_id}.dkr.ecr.${region}.amazonaws.com

# ── Create application directory ────────────────────────────────
mkdir -p /opt/ted-search
cd /opt/ted-search

# ── Write nginx.conf ────────────────────────────────────────────
cat > nginx.conf << 'NGINX_EOF'
server {
    listen 80;

    location /static/ {
        root /usr/share/nginx/html;
        expires 30d;
        add_header Cache-Control "public, no-transform";
    }

    location / {
        proxy_pass http://app:9191;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }

    location /actuator/ {
        proxy_pass http://app:9191/actuator/;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
NGINX_EOF

# ── Write docker-compose.yaml ──────────────────────────────────
cat > docker-compose.yaml << 'COMPOSE_EOF'
services:
  app:
    image: ${ecr_repo_url}:app
    container_name: ted-app
    networks:
      - ted-network
    environment:
      - MEMCACHED_CACHE_SERVERS=memcached:11211
      - MEMCACHED_CACHE_MODE=static
      - MEMCACHED_CACHE_EXPIRATIONS=3600
      - MEMCACHED_CACHE_PREFIX=memcached:spring-boot
      - MEMCACHED_CACHE_PROTOCOL=text
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:9191/actuator/health"]
      interval: 10s
      timeout: 5s
      retries: 5
    restart: always
    logging:
      driver: awslogs
      options:
        awslogs-region: ${region}
        awslogs-group: ${log_group_app}
        awslogs-stream-prefix: app

  memcached:
    image: memcached:alpine
    container_name: ted-memcached
    networks:
      - ted-network
    command: ["-m", "64"]
    restart: always
    logging:
      driver: awslogs
      options:
        awslogs-region: ${region}
        awslogs-group: ${log_group_mc}
        awslogs-stream-prefix: memcached

  nginx:
    image: ${ecr_repo_url}:proxy
    container_name: ted-proxy
    ports:
      - "80:80"
    volumes:
      - ./nginx.conf:/etc/nginx/conf.d/default.conf:ro
    networks:
      - ted-network
    depends_on:
      app:
        condition: service_healthy
    restart: always
    logging:
      driver: awslogs
      options:
        awslogs-region: ${region}
        awslogs-group: ${log_group_nginx}
        awslogs-stream-prefix: nginx

networks:
  ted-network:
    driver: bridge
COMPOSE_EOF

# ── Pull images and start the stack ─────────────────────────────
docker compose pull
docker compose up -d
