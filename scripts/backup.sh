#!/usr/bin/env bash
set -euo pipefail

: "${S3_BUCKET:?S3_BUCKET is required}"

stamp=$(date +%Y%m%d-%H%M%S)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

docker run --rm \
  -v vigil_grafana_data:/data:ro \
  -v "$work":/backup \
  alpine tar czf "/backup/grafana-$stamp.tar.gz" -C /data .

tar czf "$work/nginx-logs-$stamp.tar.gz" -C /var/log/nginx .

aws s3 cp "$work/grafana-$stamp.tar.gz" "s3://$S3_BUCKET/backups/grafana/grafana-$stamp.tar.gz"
aws s3 cp "$work/nginx-logs-$stamp.tar.gz" "s3://$S3_BUCKET/logs/nginx/nginx-logs-$stamp.tar.gz"
