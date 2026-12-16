#!/usr/bin/env bash
# B9 — load test at three levels: 1, 5 and 10 concurrent clients, 50 requests each, 1.00 transfers.
source "$(dirname "$0")/common.sh"
start_log b9_load
RESULTS="$EVID/b9_load_results.txt"

step "Environment"
echo "Date: $(date '+%Y-%m-%d %H:%M:%S %z')"
docker version --format 'Docker {{.Server.Version}}' 2>/dev/null || true
docker compose version | tr -d '\r'
docker info --format 'CPUs={{.NCPU}} Memory={{.MemTotal}} OS={{.OperatingSystem}}' 2>/dev/null | tr -d '\r'
echo "WORKER_DELAY_SECONDS=${WORKER_DELAY_SECONDS:-0} LEASE_SECONDS=${LEASE_SECONDS:-15}"
docker compose --profile cluster ps --format '{{.Service}} {{.Status}}' | tr -d '\r'
membership
echo "Per-tablet leaders before the load test:"
leaders accounts transfers ledger_entries

step "Load accounts"
LOAD_SENDER_ID="$(ensure_account "Load-$RUN_ID" 100000.00)"
LOAD_RECEIVER_ID="$(ensure_account "LoadReceiver-$RUN_ID" 0.00)"
save_state LOAD_SENDER_ID "$LOAD_SENDER_ID"; save_state LOAD_RECEIVER_ID "$LOAD_RECEIVER_ID"
TOTAL_BEFORE="$(sqlv "SELECT sum(balance) FROM accounts WHERE run_id='$RUN_ID';")"

: >"$RESULTS"
for c in 1 5 10; do
  step "Level: concurrency $c, 50 requests"
  line="$(workload 50 "$c")"
  echo "$line" | tee -a "$RESULTS"
  sleep 10   # let the workers catch up with receipts between levels
done

step "Docker resource snapshot"
docker stats --no-stream --format '{{.Name}} cpu={{.CPUPerc}} mem={{.MemUsage}}' | tr -d '\r'

step "Reconciliation after the load test"
TOTAL_AFTER="$(sqlv "SELECT sum(balance) FROM accounts WHERE run_id='$RUN_ID';")"
echo "Total balance before: $TOTAL_BEFORE   after: $TOTAL_AFTER"
sql "SELECT status,count(*) FROM transfers WHERE run_id='$RUN_ID' GROUP BY status;"

step "Done ($(now))"
echo "Results: $RESULTS"
echo "Log: $LOG"
