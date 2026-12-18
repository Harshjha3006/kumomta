#!/bin/bash
# Script to build KumoMTA ARM64 RPM using Docker on Rocky Linux 9

set -e

echo "========================================="
echo "Building KumoMTA ARM64 RPM in Docker container"
echo "========================================="
echo ""

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$SCRIPT_DIR"

OUTPUT_DIR="${SCRIPT_DIR}/rpm-output-arm64"
IMAGE="kumomta-rpm-builder:rockylinux9-arm64"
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

echo "Step 1: Building Docker image for aarch64..."
echo "NOTE: This builds natively on ARM64 hosts, including Apple Silicon Macs."
echo "      Other hosts require Docker ARM64 emulation support."
echo ""

docker build \
    --platform linux/arm64 \
    -f "$SCRIPT_DIR/Dockerfile.rockylinux9-arm64" \
    -t "$IMAGE" \
    --target builder \
    "${BUILD_ARGS[@]}" \
    "$BUILD_CONTEXT"

echo ""
echo "Step 2: Extracting RPM package..."
CONTAINER_ID=$(docker create --platform linux/arm64 "$IMAGE")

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

echo "To install on a remote ARM64 Rocky Linux server, run:"
echo "  scp $OUTPUT_DIR/*.rpm user@remote-server:/tmp/"
echo "  ssh user@remote-server 'sudo dnf install -y /tmp/*.rpm'"
echo ""
