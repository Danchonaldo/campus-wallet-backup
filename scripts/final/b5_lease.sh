#!/usr/bin/env bash
# B5 — kill the worker that claimed a job mid-job; the other worker reclaims it after the lease.
source "$(dirname "$0")/common.sh"
start_log b5_lease
job_row() { sqlv "SELECT status||' | '||coalesce(worker_id,'-')||' | attempts='||attempts||' | lease_until='||coalesce(to_char(lease_until,'HH24:MI:SS'),'-')||' | db_now='||to_char(now(),'HH24:MI:SS') FROM backup_jobs WHERE file_id='$1';"; }

step "Experiment settings: WORKER_DELAY_SECONDS=10, LEASE_SECONDS=15, two workers"
set_env WORKER_DELAY_SECONDS 10
set_env LEASE_SECONDS 15
docker compose --profile cluster up -d --force-recreate backup-worker-1 backup-worker-2
sleep 8

step "Upload a file; watch its backup job"
printf 'Lease recovery test for %s at %s\n' "$RUN_ID" "$(date)" >"$TMP/lease-test.txt"
curl -s -X POST "$API/files?owner_name=lease-test" -H "X-Admin-Token: $ADMIN_TOKEN" \
  -F "file=@$TMP/lease-test.txt;filename=lease-test.txt" | tee "$TMP/up.json"; echo
FILE_ID="$(jget "['file_id']" <"$TMP/up.json")"
save_state LEASE_FILE_ID "$FILE_ID"

OWNER=""
for i in $(seq 1 40); do
  row="$(job_row "$FILE_ID")"; echo "$(now)  $row"
  case "$row" in RUNNING*) OWNER="$(echo "$row" | cut -d'|' -f2 | tr -d ' ')"; break;; esac
  sleep 0.5
done
[ -n "$OWNER" ] || { echo "job was never seen RUNNING"; exit 1; }
OTHER="worker-1"; [ "$OWNER" = "worker-1" ] && OTHER="worker-2"
echo "First owner: $OWNER (it sleeps ${WORKER_DELAY_SECONDS}s before copying)"

step "Kill $OWNER mid-job ($(now))"
docker compose kill "backup-$OWNER"
sql "SELECT job_id,status,worker_id,attempts,lease_until FROM backup_jobs WHERE file_id='$FILE_ID';"

step "Wait for the lease to expire and $OTHER to reclaim the job"
last=""
for i in $(seq 1 60); do
  row="$(job_row "$FILE_ID")"
  [ "$row" != "$last" ] && echo "$(now)  $row"; last="$row"
  case "$row" in VERIFIED*) break;; esac
  sleep 2
done
sql "SELECT job_id,status,worker_id,attempts,lease_until,last_error FROM backup_jobs WHERE file_id='$FILE_ID';"
curl -s "$API/files/$FILE_ID" | pretty

step "Logs of $OTHER"
docker compose logs --tail=40 "backup-$OTHER" | tr -d '\r' | grep -E "starting|verified|failed|ignored|$FILE_ID" || true

step "Restart $OWNER and reset the experiment settings"
docker compose start "backup-$OWNER"
set_env WORKER_DELAY_SECONDS 0
docker compose --profile cluster up -d --force-recreate backup-worker-1 backup-worker-2
grep -E '^(WORKER_DELAY_SECONDS|LEASE_SECONDS)' .env

step "Done ($(now))"
echo "Log: $LOG"
