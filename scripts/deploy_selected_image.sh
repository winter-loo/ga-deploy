#!/usr/bin/env bash
set -euo pipefail

DRY_RUN="false"
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN="true"
  shift
fi

TARGET="${1:-}"
FULL_IMAGE="${2:-${FULL_IMAGE:-}}"
PROJECT_ID="${PROJECT_ID:-gen-lang-client-0344850940}"
LOCATION="${LOCATION:-asia-northeast1}"
REPOSITORY="${REPOSITORY:-anki}"
IMAGE="${IMAGE:-anki-web-api}"
LATEST_CHANNEL_TAG="${LATEST_CHANNEL_TAG:-latest}"

if [[ -z "${TARGET}" || ( "${TARGET}" != "stable" && "${TARGET}" != "nightly" ) ]]; then
  echo "usage: $0 [--dry-run] <stable|nightly> [<full-image>|latest]" >&2
  exit 1
fi

resolve_latest_google_image() {
  local base_path="${LOCATION}-docker.pkg.dev/${PROJECT_ID}/${REPOSITORY}/${IMAGE}"
  local digest=""

  digest="$(gcloud artifacts docker images list "${base_path}" \
    --include-tags \
    --sort-by='~UPDATE_TIME' \
    --limit=1 \
    --format='value(DIGEST)')"

  if [[ -z "${digest}" ]]; then
    echo "could not resolve latest Google-built image from ${base_path}" >&2
    exit 1
  fi

  if [[ "${digest}" != sha256:* ]]; then
    digest="$(printf '%s\n' "${digest}" | grep -o 'sha256:[[:alnum:]]\+' | head -n1 || true)"
  fi

  if [[ -z "${digest}" ]]; then
    echo "resolved latest image but could not extract digest from gcloud output" >&2
    exit 1
  fi

  printf '%s@%s\n' "${base_path}" "${digest}"
}

if [[ -z "${FULL_IMAGE}" || "${FULL_IMAGE}" == "latest" ]]; then
  FULL_IMAGE="$(resolve_latest_google_image)"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Resolved ${TARGET} image: ${FULL_IMAGE}" >&2

if [[ "${DRY_RUN}" == "true" ]]; then
  printf '%s\n' "${FULL_IMAGE}"
  exit 0
fi

FULL_IMAGE="${FULL_IMAGE}" "${SCRIPT_DIR}/deploy_t1.sh" "${TARGET}"
