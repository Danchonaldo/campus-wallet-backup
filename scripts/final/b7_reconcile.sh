#!/usr/bin/env bash
# B7 — reconcile the wallet and run the whole integration suite.
source "$(dirname "$0")/common.sh"
start_log b7_reconcile

step "Total balance per RUN_ID (transfers move value, never create or destroy it)"
sql 'SELECT run_id,sum(balance) AS total_balance FROM accounts GROUP BY run_id;'

step "Transfers that do NOT have exactly one DEBIT and one CREDIT of equal amount (must be 0 rows)"
sql "SELECT t.transfer_id,count(*) AS entries,
  count(*) FILTER (WHERE l.direction='DEBIT') AS debits,
  count(*) FILTER (WHERE l.direction='CREDIT') AS credits,
  sum(CASE WHEN l.direction='DEBIT' THEN l.amount ELSE -l.amount END) AS net
FROM transfers t JOIN ledger_entries l USING(transfer_id)
GROUP BY t.transfer_id
HAVING count(*)<>2
  OR count(*) FILTER (WHERE l.direction='DEBIT')<>1
  OR count(*) FILTER (WHERE l.direction='CREDIT')<>1
  OR sum(CASE WHEN l.direction='DEBIT' THEN l.amount ELSE -l.amount END)<>0;"

step "Counts"
sql "SELECT (SELECT count(*) FROM accounts WHERE run_id='$RUN_ID') AS accounts,
  (SELECT count(*) FROM transfers WHERE run_id='$RUN_ID') AS transfers,
  (SELECT count(*) FROM ledger_entries) AS ledger_entries,
  (SELECT count(*) FROM files WHERE run_id='$RUN_ID') AS files,
  (SELECT count(*) FROM backup_jobs WHERE status='VERIFIED') AS verified_backups;"

step "Integration suite (inside the api container)"
docker compose exec -T api pytest -v tests/test_integration.py 2>&1 | tr -d '\r'

step "Done ($(now))"
echo "Log: $LOG"
