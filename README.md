# ga-deploy

Standalone Google Artifact deploy service for shipping Google-built `anki-service` images.

This repo exists because deploy orchestration and deploy UI should **not** live inside `anki-service` itself.

## What it does

Current MVP capabilities:

- inspect the currently running `stable` and `nightly` containers on t1
- query `/version` from the local stable/nightly services on ports `8000` and `8001`
- list recent Google Artifact Registry images for `anki-web-api`
- deploy a **selected immutable image digest** to `stable` or `nightly`
- deploy the **latest Google-built image** to `stable` or `nightly`
- show deploy stdout/stderr and refreshed post-deploy status in the web UI

## Prerequisites

Before running this service, make sure the host has:

- Python 3 with a working virtual environment or equivalent runtime
- `fastapi`, `uvicorn`, and `pydantic` installed in the chosen Python environment
- `gcloud` installed and authenticated for the project that owns the Artifact Registry images
- Docker installed and permission to run `docker inspect`, `docker pull`, and container replacement commands
- network access to Google Artifact Registry
- local access to the Anki service instances that expose:
  - `http://127.0.0.1:8000/version`
  - `http://127.0.0.1:8001/version`

If deploying on t1 behind nginx, you will also want:

- a systemd unit for `ga-deploy`
- an nginx location block that mounts the service under a chosen prefix such as `/deploy`
- nginx Basic Auth in front of `/deploy/`, because this is an operator-only deploy console

Deployment reference files from the live t1 setup are included in this repo:

- `deploy/ga-deploy.service`
- `deploy/nginx-deploy-location.conf`

## t1 nginx Basic Auth

The live t1 deploy console is exposed at:

- `https://deeloo.cn/deploy/`

It is protected by nginx Basic Auth before requests are proxied to the local FastAPI service on `127.0.0.1:8090`.

The nginx location should include:

```nginx
location /deploy/ {
    auth_basic "Deploy Service";
    auth_basic_user_file /etc/nginx/.ga_deploy_htpasswd;

    proxy_pass http://127.0.0.1:8090/;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-Prefix /deploy;
    proxy_connect_timeout 10s;
    proxy_send_timeout 300s;
    proxy_read_timeout 300s;
}
```

Current live t1 setup uses:

- auth file: `/etc/nginx/.ga_deploy_htpasswd`
- realm: `Deploy Service`
- user: `winterloo`

Do **not** commit plaintext passwords or generated htpasswd hashes. Store only the htpasswd file on the server with restricted permissions.

To create or rotate the deploy-console credential on t1 without installing Apache `htpasswd`:

```bash
USER_NAME="winterloo"
read -rsp "Deploy password: " PASS; echo
HASH="$(openssl passwd -apr1 "$PASS")"
unset PASS
printf '%s:%s\n' "$USER_NAME" "$HASH" | sudo tee /etc/nginx/.ga_deploy_htpasswd >/dev/null
sudo chown root:www-data /etc/nginx/.ga_deploy_htpasswd
sudo chmod 0640 /etc/nginx/.ga_deploy_htpasswd
sudo nginx -t
sudo systemctl reload nginx
```

Verification after reload:

```bash
# Upstream service should remain healthy on the host.
curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8090/

# Public route without credentials should challenge.
curl -sS -o /dev/null -D - https://deeloo.cn/deploy/ | grep -i '^www-authenticate:'

# Public route with credentials should return the deploy UI.
curl -sS -u winterloo:'<password>' -o /dev/null -w '%{http_code}\n' https://deeloo.cn/deploy/
```

## Architecture

This service is intentionally separate from `anki-service`.

- `anki-service` is only the app being deployed
- `ga-deploy` is the control plane / operator UI
- deploy scripts now live in this repo under `scripts/`
- the web app shells out to those scripts and to local `docker` / `gcloud` commands on the host where it runs

For the current MVP, this service is meant to run **on t1 itself**.

## UI model

The current page is a lightweight, revision-style deploy console inspired by the Google Cloud Run revisions page.

It currently includes:

- cluster summary
- running service cards for `stable` and `nightly`
- a revision-like list of recent Google-built images
- buttons to deploy a selected revision to either channel
- buttons to deploy the latest available revision
- a deploy log panel with command result output

## Scripts

### `scripts/deploy_t1.sh`

Deploys a fully specified image to one of:

- `stable`
- `nightly`

It handles:

- target-specific container name / port / env-file / data dir
- Docker login for Google Artifact Registry when needed
- `docker pull`
- container replacement with `docker run -d`

### `scripts/deploy_selected_image.sh`

Wrapper that either:

- accepts a fully specified image reference, or
- resolves the latest Google-built image from Artifact Registry

Then it delegates to `deploy_t1.sh`.

## Local run

```bash
cd /home/ldd/memit-workspace/ga-deploy
python -m venv .venv
source .venv/bin/activate
pip install fastapi uvicorn
uvicorn app:app --host 0.0.0.0 --port 8090
```

Or:

```bash
./run.sh
```

Then open:

- <http://localhost:8090>

## Required runtime environment

Expected on the host running this service:

- `gcloud` installed and authenticated
- Docker installed
- permission to run `docker inspect` and deploy commands (either directly or via `sudo`)
- local access to the running services:
  - `http://127.0.0.1:8000/version`
  - `http://127.0.0.1:8001/version`

## Config knobs

Environment variables supported by `app.py`:

- `GA_DEPLOY_DIR`
  - defaults to the repo root
- `GAR_IMAGE_REF`
  - defaults to:
    - `asia-northeast1-docker.pkg.dev/gen-lang-client-0344850940/anki/anki-web-api`

## API endpoints

Current lightweight backend endpoints:

- `GET /healthz`
- `GET /ops/status`
- `GET /ops/images?limit=12`
- `POST /ops/deploy`

Example deploy payload:

```json
{
  "target": "stable",
  "full_image": "asia-northeast1-docker.pkg.dev/gen-lang-client-0344850940/anki/anki-web-api@sha256:...",
  "use_latest": false
}
```

Or to deploy latest automatically:

```json
{
  "target": "nightly",
  "use_latest": true
}
```

## Current t1 assumptions

This project currently assumes the t1 machine has these service channels:

### Stable

- container: `anki-service`
- port: `8000`
- env file: `/opt/anki-service/.env`
- data dir: `/opt/anki-service/user_data`

### Nightly

- container: `anki-service-nightly`
- port: `8001`
- env file: `/opt/anki-service-nightly/.env`
- data dir: `/opt/anki-service-nightly/user_data`

## Why this repo exists

This repo is the result of explicitly moving deploy responsibilities **out of** `anki-service`.

That means:

- no deploy dashboard inside `anki-service`
- no `/ops/*` deploy API inside `anki-service`
- deploy scripts and deploy UI evolve independently here

## Next likely improvements

Likely next steps for refinement:

- highlight which listed revision matches current `stable` / `nightly`
- show clearer latest/current badges
- make the revisions list feel even closer to Cloud Run
- add safer deploy confirmations / guardrails
- add a production run mode on t1 (systemd / reverse proxy / containerized deploy-service)
