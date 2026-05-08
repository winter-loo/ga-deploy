from __future__ import annotations

import json
import os
import subprocess
import urllib.request
from pathlib import Path
from typing import Any

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

APP_ROOT = Path(__file__).resolve().parent
STATIC_DIR = APP_ROOT / "static"
SERVICE_ROOT = Path(os.environ.get("GA_DEPLOY_DIR", str(APP_ROOT)))
SCRIPTS_DIR = SERVICE_ROOT / "scripts"
DEPLOY_SELECTED_IMAGE_SCRIPT = SCRIPTS_DIR / "deploy_selected_image.sh"
GAR_IMAGE_REF = os.environ.get(
    "GAR_IMAGE_REF",
    "asia-northeast1-docker.pkg.dev/gen-lang-client-0344850940/anki/anki-web-api",
)
ROOT_PATH = os.environ.get("ROOT_PATH", "")

app = FastAPI(title="ga deploy", root_path=ROOT_PATH)


class DeployRequest(BaseModel):
    target: str
    full_image: str | None = None
    use_latest: bool = False


def run_command(command: list[str], *, cwd: Path | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command,
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
        check=check,
    )


def run_json_command(command: list[str], *, check: bool = True) -> Any:
    completed = run_command(command, check=check)
    if completed.returncode != 0:
        raise RuntimeError(completed.stderr or completed.stdout or f"command failed: {command}")
    return json.loads(completed.stdout or "[]")


def run_json_command_any(commands: list[list[str]]) -> Any:
    last_error: Exception | None = None
    for command in commands:
        try:
            return run_json_command(command)
        except Exception as exc:
            last_error = exc
    if last_error:
        raise last_error
    raise RuntimeError("no commands provided")


def docker_container_info(name: str) -> dict[str, Any]:
    try:
        info = run_json_command_any([
            ["docker", "inspect", name],
            ["sudo", "docker", "inspect", name],
        ])[0]
        state = info.get("State", {}) or {}
        return {
            "name": name,
            "running": bool(state.get("Running")),
            "status": state.get("Status", ""),
            "exitCode": state.get("ExitCode"),
            "startedAt": state.get("StartedAt", ""),
            "finishedAt": state.get("FinishedAt", ""),
            "image": info.get("Config", {}).get("Image", ""),
        }
    except Exception:
        return {"name": name, "running": False, "status": "missing", "image": ""}


def image_digest(image: str | None) -> str:
    text = image or ""
    if "@" in text:
        return text.rsplit("@", 1)[1]
    return text


def deploy_summary(target: str, requested_image: str | None, before: dict[str, Any], after: dict[str, Any], code: int) -> dict[str, Any]:
    target_status = after.get(target, {}) or {}
    before_target = before.get(target, {}) or {}
    target_image = target_status.get("image", "")
    requested_digest = image_digest(requested_image)
    target_digest = image_digest(target_image)
    image_matches = bool(requested_digest and target_digest and requested_digest == target_digest)
    service_running = bool(target_status.get("running"))
    success = code == 0 and service_running and (image_matches if requested_digest else True)
    return {
        "target": target,
        "success": success,
        "message": "Deploy succeeded" if success else "Deploy failed or needs attention",
        "exitCode": code,
        "serviceRunning": service_running,
        "requestedImage": requested_image or "latest",
        "beforeImage": before_target.get("image", ""),
        "afterImage": target_image,
        "imageChanged": bool(before_target.get("image") and before_target.get("image") != target_image),
        "imageMatchesRequest": image_matches if requested_digest else None,
    }


def fetch_local_version(url: str) -> dict[str, Any] | None:
    try:
        with urllib.request.urlopen(url, timeout=5) as response:
            return json.loads(response.read().decode("utf-8"))
    except Exception:
        return None


def build_status() -> dict[str, Any]:
    stable = docker_container_info("anki-service")
    nightly = docker_container_info("anki-service-nightly")
    stable["versionInfo"] = fetch_local_version("http://127.0.0.1:8000/version")
    nightly["versionInfo"] = fetch_local_version("http://127.0.0.1:8001/version")
    return {"stable": stable, "nightly": nightly}


@app.get("/ops/status")
@app.get("/status")
def ops_status() -> dict[str, Any]:
    return build_status()


@app.get("/ops/images")
@app.get("/images")
def ops_images(limit: int = 12) -> dict[str, Any]:
    command = [
        "gcloud",
        "artifacts",
        "docker",
        "images",
        "list",
        GAR_IMAGE_REF,
        "--include-tags",
        "--sort-by=~UPDATE_TIME",
        f"--limit={limit}",
        "--format=json",
    ]
    try:
        rows = run_json_command(command)
    except Exception as exc:
        return {
            "items": [],
            "error": str(exc),
            "command": command,
        }

    items = []
    for row in rows:
        digest = row.get("digest") or row.get("version", "")
        items.append(
            {
                "image": row.get("package", GAR_IMAGE_REF),
                "digest": digest,
                "fullImage": f"{GAR_IMAGE_REF}@{digest}" if digest else "",
                "createTime": row.get("createTime", ""),
                "updateTime": row.get("updateTime", ""),
                "tags": row.get("tags", []) or [],
            }
        )
    return {"items": items}


@app.post("/ops/deploy")
def ops_deploy(req: DeployRequest) -> dict[str, Any]:
    if req.target not in {"stable", "nightly"}:
        raise HTTPException(400, "target must be stable or nightly")

    if req.use_latest:
        command = [str(DEPLOY_SELECTED_IMAGE_SCRIPT), req.target, "latest"]
    else:
        if not req.full_image:
            raise HTTPException(400, "full_image is required unless use_latest=true")
        command = [str(DEPLOY_SELECTED_IMAGE_SCRIPT), req.target, req.full_image]

    before_status = build_status()
    completed = run_command(command, cwd=SERVICE_ROOT, check=False)
    after_status = build_status()
    requested_image = None if req.use_latest else req.full_image
    summary = deploy_summary(req.target, requested_image, before_status, after_status, completed.returncode)
    return {
        "ok": summary["success"],
        "code": completed.returncode,
        "stdout": completed.stdout,
        "stderr": completed.stderr,
        "command": command,
        "target": req.target,
        "requestedImage": requested_image or "latest",
        "summary": summary,
        "beforeStatus": before_status,
        "status": after_status,
    }


@app.get("/healthz")
def healthz() -> dict[str, bool]:
    return {"ok": True}


@app.get("/", include_in_schema=False)
def index() -> FileResponse:
    return FileResponse(STATIC_DIR / "index.html")


app.mount("/static", StaticFiles(directory=STATIC_DIR), name="static")
