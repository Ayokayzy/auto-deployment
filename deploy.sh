#!/usr/bin/env bash
set -euo pipefail

### ------------- Quick flags -------------
CLEANUP=false
DRY_RUN=false
HELP=false

while (( "$#" )); do
  case "$1" in
    --cleanup) CLEANUP=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    --help) HELP=true; shift ;;
    *) break ;;
  esac
done

if [ "$HELP" = true ]; then
  cat <<USAGE
Usage: ./deploy.sh [--dry-run] [--cleanup]
  --dry-run   : run validation steps without changing remote state
  --cleanup   : remove deployed app (remote containers, nginx config)
USAGE
  exit 0
fi

### ------------- Logging & traps -------------
LOGFILE="deploy_$(date +%Y%m%d_%H%M%S).log"
# don't echo secrets; we won't include PAT in any echo
exec > >(tee -a "$LOGFILE") 2>&1

trap 'echo "✖ Error at line $LINENO. Exiting (see $LOGFILE)"; exit 99' ERR
trap 'echo "⚡ Script exited. See $LOGFILE for details."' EXIT

log() { printf "%s [%s] %s\n" "$(date --iso-8601=seconds)" "$1" "$2"; }
info()  { log "INFO" "$1"; }
warn()  { log "WARN" "$1"; }
fatal() { log "ERROR" "$1"; exit "${2-1}"; }

### ------------- Dev/test mode (toggle while building) -------------
dev_mode=true


  # interactive prompts omitted for brevity; assume your ask() exists
  echo "Run with dev_mode=true or implement prompts."
  exit 1
# fi

# normalize key path
SSH_KEY_PATH="${SSH_KEY_PATH/#\~/$HOME}"

### ------------- Derived vars -------------
REPO_NAME="$(basename "${GIT_REPO_URL%.git}")"
LOCAL_REPO_PATH="$(pwd)/$REPO_NAME"
SSH_OPTS="-i $SSH_KEY_PATH -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"

info "Starting deploy for repo: $REPO_NAME -> $SSH_USER@$SSH_HOST (app port: $APP_PORT)"
if [ "$DRY_RUN" = true ]; then info "DRY RUN enabled — no destructive actions will occur."; fi
if [ "$CLEANUP" = true ]; then info "--cleanup requested — script will remove deployed resources on remote target."; fi

### ------------- Step 2: Clone or pull repo -------------
info "Step 2: clone/pull repository"
if [ -d "$REPO_NAME/.git" ]; then
  info "Local repo exists — fetching updates"
  git -C "$REPO_NAME" fetch --all --prune || fatal "git fetch failed" 20
  git -C "$REPO_NAME" checkout "$BRANCH" || git -C "$REPO_NAME" checkout -b "$BRANCH" "origin/$BRANCH" || fatal "checkout failed" 21
  git -C "$REPO_NAME" pull origin "$BRANCH" || warn "git pull non-fatal"
else
  info "Cloning repo (https) into $REPO_NAME"
  # use netrc would be better in CI; for dev_mode we directly pass token
  # NOTE: we don't print PAT anywhere
  git clone --depth 1 --branch "$BRANCH" "https://${GIT_PAT}@${GIT_REPO_URL#https://}" "$REPO_NAME" || fatal "git clone failed" 22
fi
info "Repo ready: $LOCAL_REPO_PATH"

### ------------- Step 3: cd into repo & verify Docker files -------------
info "Step 3: verify docker config inside repo"
if [ ! -d "$REPO_NAME" ]; then fatal "repo dir missing after clone" 23; fi
cd "$REPO_NAME"
info "PWD: $(pwd)"
HAS_DOCKERFILE=false
if [ -f Dockerfile ]; then HAS_DOCKERFILE=true; info "Dockerfile found"; fi
if [ -f docker-compose.yml ] || [ -f docker-compose.yaml ]; then HAS_DOCKERFILE=true; info "docker-compose found"; fi
if [ "$HAS_DOCKERFILE" = false ]; then warn "No Dockerfile or docker-compose.yml found — will continue (maybe static or build elsewhere)"; fi

### ------------- Step 4: SSH connectivity checks -------------
info "Step 4: SSH checks"
if [ -z "$SSH_USER" ] || [ -z "$SSH_HOST" ]; then fatal "SSH_USER or SSH_HOST empty" 40; fi
if [ ! -f "$SSH_KEY_PATH" ]; then fatal "SSH key not found at $SSH_KEY_PATH" 41; fi
if [ ! -r "$SSH_KEY_PATH" ]; then fatal "SSH key not readable (chmod 600?)" 42; fi

if ping -c 2 "$SSH_HOST" &>/dev/null; then info "Ping OK: $SSH_HOST reachable"; else warn "Ping failed (ICMP blocked?) — will still try SSH"; fi

if ssh $SSH_OPTS "$SSH_USER@$SSH_HOST" "echo SSH_OK" &>/dev/null; then info "SSH auth OK"; else fatal "SSH dry-run failed — check key, user, firewall" 43; fi

### If cleanup requested: perform remote cleanup and exit
if [ "$CLEANUP" = true ]; then
  info "Cleanup mode — removing remote app, containers and nginx config"
  ssh $SSH_OPTS "$SSH_USER@$SSH_HOST" bash -s <<REMOTECLN
set -euo pipefail
echo "Remote cleanup started"
# stop and remove containers named after repo
if sudo docker ps -a --format '{{.Names}}' | grep -q '^$REPO_NAME$'; then
  sudo docker stop $REPO_NAME || true
  sudo docker rm $REPO_NAME || true
fi
# attempt docker-compose down if compose exists
if [ -d ~/app ] && [ -f ~/app/docker-compose.yml ]; then
  cd ~/app
  sudo docker-compose down -v || true
fi
# remove remote app folder
sudo rm -rf ~/app || true
# remove nginx config
sudo rm -f /etc/nginx/sites-enabled/app.conf /etc/nginx/sites-available/app.conf || true
sudo systemctl reload nginx || true
echo "Remote cleanup complete"
REMOTECLN
  info "Cleanup finished. Exiting."
  exit 0
fi

### ------------- Step 5: Prepare remote environment -------------
info "Step 5: prepare remote host (update/install docker/nginx/compose)"
if [ "$DRY_RUN" = true ]; then info "DRY RUN: skipping remote installs"; else
ssh $SSH_OPTS "$SSH_USER@$SSH_HOST" bash -s <<'REMOTEPREP'
set -euo pipefail
echo "Updating apt..."
sudo apt-get update -y
sudo apt-get upgrade -y

# Docker
if ! command -v docker &>/dev/null; then
  echo "Installing Docker..."
  curl -fsSL https://get.docker.com -o get-docker.sh
  sudo sh get-docker.sh
  sudo usermod -aG docker "$USER" || true
else
  echo "Docker already installed"
fi

# Docker Compose (install via apt or binary)
if ! command -v docker-compose &>/dev/null; then
  echo "Installing docker-compose..."
  sudo apt-get install -y docker-compose || true
fi

# Nginx
if ! command -v nginx &>/dev/null; then
  echo "Installing nginx..."
  sudo apt-get install -y nginx
else
  echo "nginx already installed"
fi

# enable/start
sudo systemctl enable docker
sudo systemctl start docker
sudo systemctl enable nginx
sudo systemctl start nginx

echo "Versions:"
docker --version || true
docker-compose --version || true
nginx -v || true
REMOTEPREP
fi

### ------------- Step 6: Transfer + Deploy -------------
info "Step 6: transfer project and deploy"

# ensure remote app dir exists
if [ "$DRY_RUN" = true ]; then
  info "DRY RUN: skipping file transfer and deploy"
else
  # prefer rsync (preserves permissions, resumable)
  info "Transferring project to remote: ~/app"
  rsync -az --delete -e "ssh $SSH_OPTS" "./" "$SSH_USER@$SSH_HOST:~/app/" || fatal "rsync failed" 60

  # remote deploy: stop existing, then deploy
  ssh $SSH_OPTS "$SSH_USER@$SSH_HOST" bash -s <<'EOF'
set -euo pipefail
echo "Remote deploy: enter ~/app"
cd ~/app

# make sure files present
if [ ! -f Dockerfile ] && [ ! -f docker-compose.yml ]; then
  echo "No Dockerfile or docker-compose.yml in ~/app — aborting remote deploy"
  exit 61
fi

# stop previous container if exists
if sudo docker ps -a --format '{{.Names}}' | grep -q "^$REPO_NAME$"; then
  echo "Stopping previous container $REPO_NAME"
  sudo docker stop "$REPO_NAME" || true
  sudo docker rm "$REPO_NAME" || true
fi

if [ -f docker-compose.yml ]; then
  echo "Docker-compose deployment"
  sudo docker-compose down || true
  sudo docker-compose build --no-cache
  sudo docker-compose up -d
else
  echo "Dockerfile build & run"
  APP_NAME="$REPO_NAME"
  sudo docker build -t "$APP_NAME" .
  # remove any existing container with this name
  if sudo docker ps -a --format '{{.Names}}' | grep -q "^$APP_NAME$"; then
    sudo docker rm -f "$APP_NAME" || true
  fi
  sudo docker run -d --name "$APP_NAME" -p "${APP_PORT}:${APP_PORT}" "$APP_NAME"
fi

# small wait for container to start
sleep 3

# show running containers
sudo docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'

# show logs of app container (tail)
CONTAINER_ID=$(sudo docker ps -q | head -n 1)
if [ -n "$CONTAINER_ID" ]; then
  echo "Last lines of logs:"
  sudo docker logs "$CONTAINER_ID" --tail 10 || true
fi
EOF
fi

info "Step 6 completed"


### ------------- Step 7: Nginx reverse proxy -------------
info "Step 7: configure nginx reverse proxy"
if [ "$DRY_RUN" = true ]; then
  info "DRY RUN: skipping nginx config"
else
ssh $SSH_OPTS "$SSH_USER@$SSH_HOST" bash -s <<NGINXCFG
set -euo pipefail
sudo mkdir -p /etc/nginx/sites-available /etc/nginx/sites-enabled

# write config (idempotent)
sudo tee /etc/nginx/sites-available/app.conf > /dev/null <<CONF
server {
    listen 80;
    server_name _;

    location / {
        proxy_pass http://127.0.0.1:${APP_PORT};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_cache_bypass \$http_upgrade;
    }
}
CONF

sudo ln -sf /etc/nginx/sites-available/app.conf /etc/nginx/sites-enabled/app.conf
sudo nginx -t
sudo systemctl reload nginx
NGINXCFG
fi
info "Step 7 completed"

### ------------- Step 8: Validate deployment -------------
info "Step 8: validating deployment"
ssh $SSH_OPTS "$SSH_USER@$SSH_HOST" bash -s <<VALID
set -euo pipefail
echo "Checking docker service..."
if systemctl is-active --quiet docker; then echo "docker active"; else echo "docker not active"; exit 71; fi

echo "Checking running containers..."
RUNNING=\$(sudo docker ps --format '{{.Names}}')
if [ -z "\$RUNNING" ]; then echo "no containers running"; exit 72; else echo "\$RUNNING"; fi

echo "Testing app on port ${APP_PORT} locally"
if curl -sSf http://127.0.0.1:${APP_PORT} >/dev/null; then echo "app ok on ${APP_PORT}"; else echo "app not responding on ${APP_PORT}"; exit 73; fi

echo "Testing nginx proxy (http://localhost)"
if curl -sSf http://127.0.0.1/ >/dev/null; then echo "nginx proxy ok"; else echo "nginx proxy failed"; exit 74; fi
VALID

info "Step 8 completed — deployment validated"

### ------------- Final notes & exit -------------
echo
echo "🎉 All done. Log: $LOGFILE"
echo "App address (http): http://$SSH_HOST/"
exit 0
