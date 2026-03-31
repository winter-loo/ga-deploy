# t1-deploy-service

Standalone deploy service for shipping Google-built `anki-service` images onto the t1 server.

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

- a systemd unit for `t1-deploy-service`
- an nginx location block that mounts the service under a chosen prefix such as `/deploy`

Deployment reference files from the live t1 setup are included in this repo:

- `deploy/t1-deploy-service.service`
- `deploy/nginx-deploy-location.conf`

## Architecture

This service is intentionally separate from `anki-service`.

- `anki-service` is only the app being deployed
- `t1-deploy-service` is the control plane / operator UI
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
cd /home/ldd/memit-workspace/t1-deploy-service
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

- `T1_DEPLOY_SERVICE_DIR`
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
