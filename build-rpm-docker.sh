#!/bin/bash
# Script to build KumoMTA RPM using Docker on Rocky Linux 9

set -e

echo "========================================="
echo "Building KumoMTA RPM in Docker container"
echo "========================================="
echo ""

# Get the directory where this script is located
SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$SCRIPT_DIR"

OUTPUT_DIR="${SCRIPT_DIR}/rpm-output"
IMAGE="kumomta-rpm-builder:rockylinux9"
BUILD_CONTEXT="$SCRIPT_DIR"
BUILD_ARGS=()

cleanup() {
    if [ -n "${CONTAINER_ID:-}" ]; then
        docker rm "$CONTAINER_ID" >/dev/null || true
    fi
    if [ "$BUILD_CONTEXT" != "$SCRIPT_DIR" ]; then
        rm -rf -- "$BUILD_CONTEXT"
    fi
}
trap cleanup EXIT

case "${1:-}" in
    --profiling)
        tag=2026.09.29-b90d8bc1
        BUILD_CONTEXT=$(mktemp -d)
        git clone --quiet --depth 1 --single-branch --branch "$tag" "file://$SCRIPT_DIR" "$BUILD_CONTEXT"
        # The release packager needs Git metadata, but .dockerignore excludes .git.
        mv "$BUILD_CONTEXT/.git" "$BUILD_CONTEXT/.rpm-build-git"
        OUTPUT_DIR="${OUTPUT_DIR}-profiling"
        IMAGE="${IMAGE}-profiling"
        BUILD_ARGS=(--build-arg KUMO_PROFILING=yes)
        shift
        ;;
esac
if [ "$#" -ne 0 ]; then
    echo "Usage: $0 [--profiling]" >&2
    exit 2
fi

mkdir -p "$OUTPUT_DIR"

echo "Step 1: Building Docker image for x86_64..."
echo "NOTE: This will use emulation on Apple Silicon Macs, which is slower but produces x86_64 binaries."
echo ""

# Build for x86_64/amd64 architecture explicitly
docker build \
    --platform linux/amd64 \
    -f "$SCRIPT_DIR/Dockerfile.rockylinux9" \
    -t "$IMAGE" \
    --target builder \
    "${BUILD_ARGS[@]}" \
    "$BUILD_CONTEXT"

echo ""
echo "Step 2: Extracting RPM package..."
# Create a temporary container to copy files from
CONTAINER_ID=$(docker create --platform linux/amd64 "$IMAGE")

# Copy RPM files from the container
docker cp "$CONTAINER_ID:/output/." "$OUTPUT_DIR/"

echo ""
echo "========================================="
echo "Build completed successfully!"
echo "========================================="
echo ""
echo "RPM package(s) available in: $OUTPUT_DIR"
echo ""
ls -lh "$OUTPUT_DIR"/*.rpm 2>/dev/null || echo "No RPM files found in output directory"
echo ""
if [ "${#BUILD_ARGS[@]}" -ne 0 ]; then
    echo "Profiling RPM: deploy the specific RPM only to a bench MTA."
    echo "If the same package version is already installed, use dnf reinstall."
    exit 0
fi

echo "To install on a remote Rocky Linux server, run:"
echo "  scp $OUTPUT_DIR/*.rpm user@remote-server:/tmp/"
echo "  ssh user@remote-server 'sudo dnf install -y /tmp/*.rpm'"
echo ""
