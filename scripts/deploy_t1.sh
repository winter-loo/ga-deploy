#!/usr/bin/env bash
set -euo pipefail

TARGET="${1:-}"

if [[ -z "${TARGET}" || ( "${TARGET}" != "stable" && "${TARGET}" != "nightly" ) ]]; then
  echo "usage: $0 <stable|nightly> [image-tag]" >&2
  exit 1
fi

IMAGE_TAG="${2:-${TARGET}}"
TCR_REGISTRY="${TCR_REGISTRY:-ccr.ccs.tencentyun.com}"
TCR_NAMESPACE="${TCR_NAMESPACE:-deeloo}"
TCR_USERNAME="${TCR_USERNAME:-}"
TCR_PASSWORD="${TCR_PASSWORD:-}"
IMAGE_REPO="${IMAGE_REPO:-anki-web-api}"
DEFAULT_IMAGE="${TCR_REGISTRY}/${TCR_NAMESPACE}/${IMAGE_REPO}:${IMAGE_TAG}"
FULL_IMAGE="${FULL_IMAGE:-$DEFAULT_IMAGE}"
IMAGE_REGISTRY="${FULL_IMAGE%%/*}"
GAR_ACCESS_TOKEN="${GAR_ACCESS_TOKEN:-}"

BASE_IMAGE="${FULL_IMAGE%%@*}"
if [[ "${BASE_IMAGE##*/}" == *:* ]]; then
  BASE_IMAGE="${BASE_IMAGE%:*}"
fi

container_image_id() {
  local container="$1"
  sudo docker inspect "$container" --format '{{.Image}}' 2>/dev/null || true
}

case "${TARGET}" in
  stable)
    CONTAINER_NAME="anki-service"
    ENV_FILE="/opt/anki-service/.env"
    DATA_DIR="/opt/anki-service/user_data"
    PORT_MAPPING="8000:8000"
    ;;
  nightly)
    CONTAINER_NAME="anki-service-nightly"
    ENV_FILE="/opt/anki-service-nightly/.env"
    DATA_DIR="/opt/anki-service-nightly/user_data"
    PORT_MAPPING="8001:8000"
    ;;
esac

sudo mkdir -p "${DATA_DIR}"

if [[ "${IMAGE_REGISTRY}" == *.pkg.dev ]]; then
  if [ -z "${GAR_ACCESS_TOKEN}" ]; then
    GAR_ACCESS_TOKEN="$(gcloud auth print-access-token)"
  fi
  if [ -z "${GAR_ACCESS_TOKEN}" ]; then
    echo "missing GAR_ACCESS_TOKEN for pkg.dev image pull" >&2
    exit 1
  fi
  printf '%s' "${GAR_ACCESS_TOKEN}" | sudo docker login -u oauth2accesstoken --password-stdin "${IMAGE_REGISTRY}"
elif [ -n "${TCR_USERNAME}" ] && [ -n "${TCR_PASSWORD}" ] && [[ "${FULL_IMAGE}" == "${TCR_REGISTRY}/"* ]]; then
  echo "${TCR_PASSWORD}" | sudo docker login "${TCR_REGISTRY}" -u "${TCR_USERNAME}" --password-stdin
fi

sudo docker pull "$FULL_IMAGE"
sudo docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
sudo docker run -d \
  --name "${CONTAINER_NAME}" \
  --restart unless-stopped \
  --env-file "${ENV_FILE}" \
  -p "${PORT_MAPPING}" \
  -v "${DATA_DIR}:/user_data" \
  "$FULL_IMAGE"

case "${TARGET}" in
  stable)
    OTHER_CONTAINER="anki-service-nightly"
    ;;
  nightly)
    OTHER_CONTAINER="anki-service"
    ;;
esac

CURRENT_IMAGE_ID="$(container_image_id "${CONTAINER_NAME}")"
OTHER_IMAGE_ID="$(container_image_id "${OTHER_CONTAINER}")"

if [[ -n "${CURRENT_IMAGE_ID}" && -n "${OTHER_IMAGE_ID}" && "${CURRENT_IMAGE_ID}" == "${OTHER_IMAGE_ID}" ]]; then
  sudo docker tag "${CURRENT_IMAGE_ID}" "${BASE_IMAGE}:nightly"
  sudo docker rmi "${BASE_IMAGE}:stable" >/dev/null 2>&1 || true
  echo "Tagged ${CURRENT_IMAGE_ID} as ${BASE_IMAGE}:nightly (stable and nightly use the same image)."
elif [[ "${TARGET}" == "nightly" ]]; then
  sudo docker tag "${CURRENT_IMAGE_ID}" "${BASE_IMAGE}:nightly"
  echo "Tagged ${CURRENT_IMAGE_ID} as ${BASE_IMAGE}:nightly."
else
  sudo docker tag "${CURRENT_IMAGE_ID}" "${BASE_IMAGE}:stable"
  echo "Tagged ${CURRENT_IMAGE_ID} as ${BASE_IMAGE}:stable."
fi

sudo docker ps --filter "name=${CONTAINER_NAME}"
