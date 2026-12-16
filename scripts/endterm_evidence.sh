#!/usr/bin/env bash
# Runs the endterm workflow (lab steps A2 check, A3, A4, A5) with the same
# commands as the tutorial and saves ALL output as evidence:
#   evidence/run_<timestamp>/endterm_log.txt   + sample/backup/restored copies
#
# Usage (from the repository root, stack already running):
#   bash scripts/endterm_evidence.sh
# Windows: run it in Git Bash or WSL.
# Needs: docker compose, curl, aws CLI, python (only to read JSON).
set -euo pipefail

set -a; source .env; set +a
# WSL bash sees the Windows AWS CLI only as aws.exe
if ! command -v aws >/dev/null 2>&1 && command -v aws.exe >/dev/null 2>&1; then
  aws() { aws.exe "$@"; }
  # pass the MinIO credentials from WSL to the Windows aws.exe
  export WSLENV="AWS_ACCESS_KEY_ID:AWS_SECRET_ACCESS_KEY:AWS_DEFAULT_REGION${WSLENV:+:$WSLENV}"
fi
: "${RUN_ID:?}" "${ADMIN_TOKEN:?}" "${S3_BUCKET:?}"
S3="${S3_ENDPOINT_URL:-http://localhost:9000}"
API="${API_URL:-http://localhost:8000}"
# Command prefix used to run things inside the api container; set EXEC="" to run on the host.
EXEC="${EXEC-docker compose exec -T api}"
# JSON is parsed with Python inside the api container (no Python needed on the host).
# On the host (EXEC="") python3 is used instead.
if [ -n "$EXEC" ]; then PY="$EXEC python"; else PY="$(command -v python3 || command -v python)"; fi

# Windows tools (aws.exe, python.exe) end lines with \r; strip it so values stay clean.
json() { $PY -c "import sys,json; d=json.load(sys.stdin); print(eval('d'+sys.argv[1]))" "$1" | tr -d '\r'; }
sha() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
step() { printf '\n========== %s ==========\n' "$*"; }

TS="$(date +%Y%m%dT%H%M%S)"
DIR="evidence/run_${TS}"
mkdir -p "$DIR"
exec > >(tee "$DIR/endterm_log.txt") 2>&1

step "Context"
echo "RUN_ID:      $RUN_ID"
echo "Started:     $(date '+%Y-%m-%d %H:%M:%S %Z')"
echo "Git commit:  $(git rev-parse HEAD 2>/dev/null || echo n/a)"
echo "Bucket:      ${S3_BUCKET:0:4}…${S3_BUCKET: -4}"
docker compose ps 2>/dev/null || true

step "A2: health"
curl -s "$API/health"; echo

step "A3: upload"
printf 'Campus recovery evidence for %s\n' "$RUN_ID" > "$DIR/sample.txt"
UPLOAD="$(curl -s -X POST "$API/files?owner_name=student-a" \
  -H "X-Admin-Token: $ADMIN_TOKEN" -F "file=@$DIR/sample.txt;filename=sample.txt")"
echo "$UPLOAD"
FILE_ID="$(echo "$UPLOAD" | json "['file_id']")"
echo "FILE_ID=$FILE_ID"
sha "$DIR/sample.txt"

step "A3: wait for BACKED_UP / VERIFIED"
for i in $(seq 1 60); do
  DETAILS="$(curl -s "$API/files/$FILE_ID")"
  STATUS="$(echo "$DETAILS" | json "['file']['status']")"
  [ "$STATUS" = "BACKED_UP" ] && break
  sleep 1
done
echo "$DETAILS"
[ "$STATUS" = "BACKED_UP" ] || { echo "Backup not verified in 60 s"; exit 1; }
echo "file.status=$STATUS backup_job.status=$(echo "$DETAILS" | json "['backup_job']['status']")"
docker compose logs --tail=20 backup-worker-1 2>/dev/null || true

step "A3: verify the S3 objects independently"
aws s3 ls "s3://$S3_BUCKET/originals/$RUN_ID/$FILE_ID/" --recursive --endpoint-url "$S3"
aws s3 ls "s3://$S3_BUCKET/backups/$RUN_ID/$FILE_ID/" --recursive --endpoint-url "$S3"
aws s3 cp "s3://$S3_BUCKET/backups/$RUN_ID/$FILE_ID/sample.txt" "$DIR/backup-copy.txt" --endpoint-url "$S3"
sha "$DIR/sample.txt" "$DIR/backup-copy.txt"

ORIGINAL_KEY="$(aws s3api list-objects-v2 --bucket "$S3_BUCKET" --endpoint-url "$S3" \
  --prefix "originals/$RUN_ID/$FILE_ID/" --query 'Contents[0].Key' --output text | tr -d '\r')"
echo "ORIGINAL_KEY=$ORIGINAL_KEY"

step "Security: anonymous (unsigned) access to MinIO must be denied"
echo "GET object  -> HTTP $(curl -s -o /dev/null -w '%{http_code}' "$S3/$S3_BUCKET/$ORIGINAL_KEY")"
echo "LIST bucket -> HTTP $(curl -s -o /dev/null -w '%{http_code}' "$S3/$S3_BUCKET")"

step "A4: delete only the original"
$EXEC python scripts/simulate_loss.py "$ORIGINAL_KEY"
aws s3api head-object --bucket "$S3_BUCKET" --key "$ORIGINAL_KEY" --endpoint-url "$S3" \
  || echo "head-object failed as expected: original is gone"
echo "download original -> HTTP $(curl -s -o /dev/null -w '%{http_code}' "$API/files/$FILE_ID/download/original")"

step "A4: restore from verified backup"
curl -s -X POST "$API/files/$FILE_ID/restore" -H "X-Admin-Token: $ADMIN_TOKEN"; echo
curl -sL "$API/files/$FILE_ID/download/restored" -o "$DIR/restored-copy.txt"
sha "$DIR/sample.txt" "$DIR/restored-copy.txt"
cmp "$DIR/sample.txt" "$DIR/restored-copy.txt" && echo 'RESTORE TEST PASSED'
curl -s "$API/files/$FILE_ID"; echo

step "A5: file integration test"
$EXEC pytest -q tests/test_integration.py::test_upload_backup_loss_and_restore \
  tests/test_integration.py::test_invalid_file_requests_fail_clearly

step "Done"
echo "Finished: $(date '+%Y-%m-%d %H:%M:%S %Z')"
echo "Evidence saved in $DIR"
