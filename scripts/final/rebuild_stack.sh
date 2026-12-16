#!/usr/bin/env bash
# Rebuild the full stack on EMPTY volumes (after volumes were removed):
# bucket + versioning, volume ownership, yb1 -> yb2/yb3 (RF3), api + 2 workers.
source "$(dirname "$0")/common.sh"
start_log rebuild_stack

step "MinIO and bucket"
docker compose up -d minio
sleep 5
docker compose run --rm --no-deps -T api python - <<'PY' | tr -d '\r'
from app.storage import s3
from app.config import settings
names = [b["Name"] for b in s3.list_buckets().get("Buckets", [])]
if settings.s3_bucket not in names:
    s3.create_bucket(Bucket=settings.s3_bucket)
s3.put_bucket_versioning(Bucket=settings.s3_bucket, VersioningConfiguration={"Status": "Enabled"})
print("bucket ready (versioning enabled)")
PY

step "Volume ownership for yb1, yb2, yb3"
for n in yb1 yb2 yb3; do
  docker compose --profile cluster run --rm --no-deps --user root --entrypoint chown "$n" \
    -R yugabyte /home/yugabyte/yb_data
  echo "$n ok"
done

step "Start yb1 and wait until it accepts SQL"
docker compose up -d yb1
for i in $(seq 1 60); do
  c="$(node_count)"; echo "$(now) nodes: ${c:-0}"; [ "${c:-0}" -ge 1 ] 2>/dev/null && break; sleep 5
done

step "Start yb2 and yb3 (RF3)"
docker compose --profile cluster up -d yb2 yb3
for i in $(seq 1 60); do
  c="$(node_count)"; echo "$(now) nodes: ${c:-0}"; [ "$c" = "3" ] && break; sleep 5
done
membership

step "API and both workers"
docker compose --profile cluster up -d --build api backup-worker-1 backup-worker-2
wait_health
docker compose --profile cluster ps

step "Done ($(now))"
echo "Log: $LOG"
