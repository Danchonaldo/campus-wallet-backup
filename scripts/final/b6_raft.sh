#!/usr/bin/env bash
# B6 — YugabyteDB / Raft failure experiment:
#   test 1: one node (yb2) down during a transfer workload
#   test 2: two nodes (yb2, yb3) down -> RF3 majority lost
#   test 3: recovery of both nodes + reconciliation
source "$(dirname "$0")/common.sh"
start_log b6_raft
TABLES="accounts transfers ledger_entries"
probe() {   # probe LABEL -> 3 sequential single transfers with timing
  for i in 1 2 3; do
    s="$(date +%s%N)"
    code="$(TRANSFER_TIMEOUT=20 transfer_req "$LOAD_SENDER_ID" "$LOAD_RECEIVER_ID" 1.00 "probe-$1-$i-$(date +%s%N)" "$TMP/p.json")"
    ms=$(( ($(date +%s%N) - s) / 1000000 ))
    echo "$(now)  $1 transfer $i -> HTTP ${code:-000} in ${ms} ms  $(head -c 160 "$TMP/p.json" 2>/dev/null)"
  done
}
wait_nodes() {
  for i in $(seq 1 90); do
    c="$(timeout 20 bash -c 'source scripts/final/common.sh >/dev/null 2>&1; node_count' 2>/dev/null || echo 0)"
    echo "$(now) nodes in yb_servers(): ${c:-?}"
    [ "$c" = "3" ] && return 0
    sleep 5
  done
  return 1
}

step "Setup: load accounts"
LOAD_SENDER_ID="$(ensure_account "Load-$RUN_ID" 100000.00)"
LOAD_RECEIVER_ID="$(ensure_account "LoadReceiver-$RUN_ID" 0.00)"
save_state LOAD_SENDER_ID "$LOAD_SENDER_ID"; save_state LOAD_RECEIVER_ID "$LOAD_RECEIVER_ID"
TOTAL_BEFORE="$(sqlv "SELECT sum(balance) FROM accounts WHERE run_id='$RUN_ID';")"
echo "Total balance for $RUN_ID before experiments: $TOTAL_BEFORE"

step "Baseline: membership and per-tablet leaders (all 3 nodes up)"
membership
leaders $TABLES
probe baseline

step "TEST 1: stop yb2 during a running workload (50 requests, concurrency 5)"
workload 50 5 >"$TMP/w1.txt" 2>&1 &
WPID=$!
sleep 2
echo "$(now)  stopping yb2"
docker compose stop yb2
echo "$(now)  yb2 stopped"
wait $WPID || true
echo "Workload result while yb2 went down:"; cat "$TMP/w1.txt"
probe one-node-down
echo "$(now)  membership through yb1:"
timeout 60 bash -c 'source scripts/final/common.sh >/dev/null 2>&1; membership' || echo "(query timed out)"
echo "Tablet leaders with yb2 down (leaders that were on yb2 must have moved):"
leaders $TABLES

step "TEST 1 recovery: start yb2"
docker compose start yb2
wait_nodes || echo "yb2 did not rejoin in time"
sleep 20
leaders $TABLES
probe after-yb2-back

step "TEST 2: stop yb2 AND yb3 (RF3 majority lost)"
echo "$(now)  stopping yb2 and yb3"
docker compose stop yb2 yb3
echo "$(now)  yb2 and yb3 stopped"
probe two-nodes-down
echo "$(now)  health: $(curl -s -m 15 "$API/health" || echo 'no response within 15 s')"
echo "$(now)  membership through yb1:"
timeout 40 bash -c 'source scripts/final/common.sh >/dev/null 2>&1; membership' || echo "(query failed / timed out: no majority)"

step "TEST 3: recovery — start yb2 and yb3"
echo "$(now)  starting yb2 and yb3"
docker compose start yb2 yb3
wait_nodes || echo "nodes did not rejoin in time"
sleep 20
membership
leaders $TABLES
docker compose --profile cluster up -d api backup-worker-1 backup-worker-2
wait_health
probe recovered

step "Reconciliation after the failure tests"
TOTAL_AFTER="$(sqlv "SELECT sum(balance) FROM accounts WHERE run_id='$RUN_ID';")"
echo "Total balance before: $TOTAL_BEFORE   after: $TOTAL_AFTER   $([ "$TOTAL_BEFORE" = "$TOTAL_AFTER" ] && echo '=> UNCHANGED' || echo '=> DIFFERENT')"
sql "SELECT count(*) AS unbalanced_transfers FROM (
  SELECT t.transfer_id FROM transfers t JOIN ledger_entries l USING(transfer_id)
  GROUP BY t.transfer_id
  HAVING count(*)<>2
     OR count(*) FILTER (WHERE l.direction='DEBIT')<>1
     OR count(*) FILTER (WHERE l.direction='CREDIT')<>1
     OR sum(CASE WHEN l.direction='DEBIT' THEN l.amount ELSE -l.amount END)<>0) x;"

step "Done ($(now))"
echo "Log: $LOG"
