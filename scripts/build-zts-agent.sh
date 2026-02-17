#!/bin/bash
# =============================================================================
# build-zts-agent.sh
#
# Build the ZTS-compatible New Relic PHP agent and (optionally) upload the
# resulting tarball to an S3 bucket with a presigned download URL you can
# share with your team.
#
# Usage:
#   ./scripts/build-zts-agent.sh                  # Build only
#   ./scripts/build-zts-agent.sh --upload         # Build + upload to S3
#   ./scripts/build-zts-agent.sh --help           # Show this help
#
# Environment variables (only needed for --upload):
#   S3_BUCKET       S3 bucket name                       (required)
#   AWS_REGION      AWS region          (default: eu-west-1)
#   PRESIGN_EXPIRY  URL expiry in seconds (default: 604800 = 7 days)
# =============================================================================

set -euo pipefail

# ---- Help -------------------------------------------------------------------
if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
    sed -n '2,/^# =====/{ /^# =====/d; s/^# \?//p }' "$0"
    exit 0
fi

# ---- Configuration ----------------------------------------------------------
VERSION=$(git describe --tags --always 2>/dev/null || echo "dev")
ARTIFACT_DIR="build/zts-artifacts"
AWS_REGION="${AWS_REGION:-eu-west-1}"
PRESIGN_EXPIRY="${PRESIGN_EXPIRY:-604800}"

# ---- Build ------------------------------------------------------------------
echo ""
echo "  New Relic PHP Agent — ZTS Build"
echo "  Version: ${VERSION}"
echo ""

echo "[1/3] Building Docker image (this may take a few minutes)..."
docker build -f Dockerfile.zts-build --target builder -t nr-agent-builder .

echo "[2/3] Extracting artifacts..."
mkdir -p "${ARTIFACT_DIR}"
CONTAINER=$(docker create nr-agent-builder)
docker cp "${CONTAINER}:/usr/src/newrelic-php-agent/agent/modules/newrelic.so" \
    "${ARTIFACT_DIR}/newrelic-zts.so"
docker cp "${CONTAINER}:/usr/src/newrelic-php-agent/bin/daemon" \
    "${ARTIFACT_DIR}/newrelic-daemon"
docker rm "${CONTAINER}" > /dev/null

echo "[3/3] Creating tarball..."
TARBALL="newrelic-php-agent-zts-${VERSION}-linux.tar.gz"
tar czf "${ARTIFACT_DIR}/${TARBALL}" \
    -C "${ARTIFACT_DIR}" newrelic-zts.so newrelic-daemon

echo ""
echo "  Build complete!"
echo "  Tarball: ${ARTIFACT_DIR}/${TARBALL}"
echo "  Extension: ${ARTIFACT_DIR}/newrelic-zts.so"
echo "  Daemon: ${ARTIFACT_DIR}/newrelic-daemon"
echo ""

# ---- Optional S3 upload -----------------------------------------------------
if [ "${1:-}" = "--upload" ]; then
    if [ -z "${S3_BUCKET:-}" ]; then
        echo "Error: Set the S3_BUCKET environment variable before using --upload." >&2
        echo "  Example: S3_BUCKET=my-bucket ./scripts/build-zts-agent.sh --upload" >&2
        exit 1
    fi

    S3_KEY="newrelic/${TARBALL}"

    echo "Uploading to s3://${S3_BUCKET}/${S3_KEY} ..."
    aws s3 cp "${ARTIFACT_DIR}/${TARBALL}" "s3://${S3_BUCKET}/${S3_KEY}" \
        --region "${AWS_REGION}"

    PRESIGNED_URL=$(aws s3 presign "s3://${S3_BUCKET}/${S3_KEY}" \
        --region "${AWS_REGION}" \
        --expires-in "${PRESIGN_EXPIRY}")

    echo ""
    echo "  Upload complete!"
    echo "  Download URL (expires in $((PRESIGN_EXPIRY / 86400)) days):"
    echo "  ${PRESIGNED_URL}"
    echo ""
fi
