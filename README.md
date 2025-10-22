# Auto Deployment Script

A robust, production-grade Bash script to automate the setup, deployment, and configuration of a Dockerized application on a remote Linux server.

---

## Features

- **Interactive or Dev Mode:** Collects all required parameters (Git repo, PAT, branch, SSH details, app port) via prompts or hardcoded for development.
- **Git Operations:** Clones or updates the repository, checks out the correct branch.
- **Docker & Compose Support:** Verifies Dockerfile/docker-compose presence, builds and runs containers.
- **Remote Automation:** Uses SSH to configure the remote server, install dependencies, and deploy the app.
- **Nginx Reverse Proxy:** Dynamically configures Nginx to forward traffic to your app.
- **Validation:** Checks Docker service, container health, Nginx proxy, and app endpoint.
- **Logging & Error Handling:** Logs all actions to a timestamped log file, with traps for errors and clean exits.
- **Idempotency & Cleanup:** Safely re-runs without breaking existing setups; supports `--cleanup` flag to remove resources.

---

## Setup

1. **Clone this repository:**
   ```sh
   git clone <this-repo-url>
   cd auto-deployment
   ```

2. **Make the script executable:**
   ```sh
   chmod +x deploy.sh
   ```

3. **Prepare your SSH key and ensure remote server access.**

---

## Usage

### Deploy Application

```sh
./deploy.sh
```

- By default, runs in dev mode (edit the script to disable).
- Prompts for:
  - Git repository URL
  - Personal Access Token (PAT)
  - Branch name (optional, defaults to main)
  - SSH username, host, key path
  - Application port

### Dry Run

Validate steps without making changes:

```sh
./deploy.sh --dry-run
```

### Cleanup

Remove deployed containers, app files, and Nginx config from remote:

```sh
./deploy.sh --cleanup
```

### Help

```sh
./deploy.sh --help
```

---

## Example Workflow

1. **Deploy:**  
   Runs all steps: clone repo, transfer files, build/run containers, configure Nginx, validate deployment.

2. **Cleanup:**  
   Removes containers, app files, and Nginx config from the remote server.

3. **Logging:**  
   All actions are logged to `deploy_YYYYMMDD_HHMMSS.log`.

---

## Requirements

- Local machine: Bash, Git, rsync, SSH access.
- Remote server: Ubuntu/Debian, internet access.

---

## Notes

- **PAT Security:** Never echo or log your Personal Access Token.
- **SSL:** Nginx config is ready for SSL extension (self-signed or Certbot).
- **Docker Compose:** Supports both `docker-compose` and `docker compose`.

---

## .ignore

Create a `.ignore` file in the project root to exclude sensitive and unnecessary files from version control or deployment:

```
# .ignore

deploy_*.log
*.pem
*.key
*.crt
.env
__pycache__/
node_modules/
.DS_Store
.idea/
.vscode/
*.swp
*.bak
*.tmp
*.log
.ssh/
```

---

## License

MIT

