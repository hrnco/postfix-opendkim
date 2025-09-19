#!/usr/bin/env bash
set -euo pipefail

# -----------------------------
# Config (edit as needed)
# -----------------------------
IMAGE_POSTFIX="hrnco/postfix"
IMAGE_OPENDKIM="hrnco/opendkim"

DOCKERFILE_POSTFIX=".docker/Dockerfile.postfix"
DOCKERFILE_OPENDKIM=".docker/Dockerfile.opendkim"
CONTEXT_DIR="."           # build context pre oba imagy

# Ak chceš multi-arch build/push cez buildx, nastav napr.:
#   export BUILD_PLATFORMS="linux/amd64,linux/arm64"
BUILD_PLATFORMS="${BUILD_PLATFORMS:-}"

# Voliteľne zadaj verziu:
#   export VERSION="1.0.0"
VERSION="${VERSION:-}"

# -----------------------------
# Helpers
# -----------------------------
die() { echo "ERROR: $*" >&2; exit 1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

calc_version() {
  if [[ -n "$VERSION" ]]; then
    echo "$VERSION"
    return
  fi
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if ver=$(git describe --tags --always --dirty 2>/dev/null); then
      echo "$ver"
      return
    fi
  fi
  date +'%Y.%m.%d-%H%M'
}

ensure_login() {
  # Prefer login cez token, ak je k dispozícii
  if [[ -n "${DOCKERHUB_USER:-}" && -n "${DOCKERHUB_TOKEN:-}" ]]; then
    echo "$DOCKERHUB_TOKEN" | docker login -u "$DOCKERHUB_USER" --password-stdin >/dev/null
    echo ">> Logged in to Docker Hub as ${DOCKERHUB_USER} (via token)"
    return
  fi

  # Skús zistiť prihláseného usera
  local current
  current="$(docker info 2>/dev/null | awk -F': ' '/Username:/ {print $2}' || true)"
  if [[ -n "$current" ]]; then
    echo ">> Already logged in to Docker Hub as ${current}"
    return
  fi

  cat <<'EOF'
You are not logged in to Docker Hub.
Options:
  1) Set DOCKERHUB_USER and DOCKERHUB_TOKEN env vars for non-interactive login, e.g.:
       export DOCKERHUB_USER="youruser"
       export DOCKERHUB_TOKEN="your_pat_or_token"
     (then rerun this script)

  2) Or run interactive login now:
       docker login
EOF
  die "Not logged in to Docker Hub."
}

build_and_push() {
  local image="$1"
  local dockerfile="$2"
  local context="$3"
  local version_tag="$4"

  echo ">> Building ${image}:${version_tag}"

  if [[ -n "$BUILD_PLATFORMS" ]]; then
    # Multi-arch buildx
    need_cmd docker
    docker buildx version >/dev/null 2>&1 || die "docker buildx is required for multi-arch builds. Install/enable buildx."
    # Ensure a builder exists
    if ! docker buildx inspect multi >/dev/null 2>&1; then
      docker buildx create --name multi --use >/dev/null
    else
      docker buildx use multi >/dev/null
    fi
    docker buildx build \
      --platform "$BUILD_PLATFORMS" \
      -f "$dockerfile" \
      -t "${image}:${version_tag}" \
      -t "${image}:latest" \
      --push \
      "$context"
  else
    # Single-arch classic build + push
    docker build -f "$dockerfile" -t "${image}:${version_tag}" -t "${image}:latest" "$context"
    docker push "${image}:${version_tag}"
    docker push "${image}:latest"
  fi

  echo ">> Pushed ${image}:${version_tag} and :latest"
}

# -----------------------------
# Main
# -----------------------------
need_cmd docker
ensure_login

VER="$(calc_version)"
echo ">> Version tag: ${VER}"
echo ">> Platforms: ${BUILD_PLATFORMS:-<host default>}"

# Build & push both images
build_and_push "$IMAGE_OPENDKIM" "$DOCKERFILE_OPENDKIM" "$CONTEXT_DIR" "$VER"
build_and_push "$IMAGE_POSTFIX"  "$DOCKERFILE_POSTFIX"  "$CONTEXT_DIR" "$VER"

echo "✅ Done."
echo "   - ${IMAGE_OPENDKIM}:${VER}  (+latest)"
echo "   - ${IMAGE_POSTFIX}:${VER}   (+latest)"
