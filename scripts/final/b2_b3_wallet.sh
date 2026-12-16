#!/usr/bin/env bash
# B2 — accounts and the first atomic double-entry transfer.
# B3 — idempotent retry and the last-balance race.
source "$(dirname "$0")/common.sh"
start_log b2_b3_wallet

step "B2: accounts for this RUN_ID"
SENDER_ID="$(ensure_account "Alice-$RUN_ID" 1000.00)"
RECEIVER_ID="$(ensure_account "Bob-$RUN_ID" 100.00)"
save_state SENDER_ID "$SENDER_ID"; save_state RECEIVER_ID "$RECEIVER_ID"
echo "SENDER_ID=$SENDER_ID (Alice-$RUN_ID)"
echo "RECEIVER_ID=$RECEIVER_ID (Bob-$RUN_ID)"
A0="$(balance_of "$SENDER_ID")"; B0="$(balance_of "$RECEIVER_ID")"
echo "Balances before: Alice=$A0 Bob=$B0"

step "B2: transfer 25.00 with Idempotency-Key"
PAYMENT_KEY="pay-$RUN_ID-${1:-001}"   # e.g. `bash b2_b3_wallet.sh demo1` for a fresh key in the live demo
code="$(transfer_req "$SENDER_ID" "$RECEIVER_ID" 25.00 "$PAYMENT_KEY" "$TMP/first.json")"
echo "HTTP $code (201 = new transfer, 200 = this key was already used in an earlier run)"
pretty <"$TMP/first.json"
TRANSFER_ID="$(jget "['transfer_id']" <"$TMP/first.json")"
save_state PAYMENT_KEY "$PAYMENT_KEY"; save_state TRANSFER_ID "$TRANSFER_ID"
A1="$(balance_of "$SENDER_ID")"; B1="$(balance_of "$RECEIVER_ID")"
echo "Balances after:  Alice=$A1 Bob=$B1"

step "B2: ledger entries for the transfer"
curl -s "$API/ledger/$TRANSFER_ID" | pretty

step "B2: receipt PENDING -> UPLOADED -> BACKED_UP, transfer -> RECEIPT_READY"
wait_receipt "$TRANSFER_ID"
pretty <"$TMP/t.json"
RECEIPT_FILE_ID="$(jget "['receipt']['file_id']" <"$TMP/t.json")"
save_state RECEIPT_FILE_ID "$RECEIPT_FILE_ID"

step "B3: repeat the same request (same Idempotency-Key)"
code2="$(transfer_req "$SENDER_ID" "$RECEIVER_ID" 25.00 "$PAYMENT_KEY" "$TMP/second.json")"
echo "HTTP $code2"
T2="$(jget "['transfer_id']" <"$TMP/second.json")"
echo "first transfer_id:  $TRANSFER_ID"
echo "second transfer_id: $T2"
[ "$T2" = "$TRANSFER_ID" ] && echo "SAME TRANSFER: yes" || echo "SAME TRANSFER: NO"
A2="$(balance_of "$SENDER_ID")"; B2="$(balance_of "$RECEIVER_ID")"
echo "Balances after retry: Alice=$A2 Bob=$B2 (unchanged: $([ "$A2" = "$A1" ] && [ "$B2" = "$B1" ] && echo yes || echo NO))"
sql "SELECT transfer_id, count(*) AS ledger_entries FROM ledger_entries WHERE transfer_id='$TRANSFER_ID' GROUP BY transfer_id;"

step "B3: race for the last 100 credits (two different keys, sent at the same moment)"
TS="$(date +%H%M%S)"
POOR="$(ensure_account "Poor-$RUN_ID-$TS" 100.00)"
R1="$(ensure_account "Receiver1-$RUN_ID-$TS" 0.00)"
R2="$(ensure_account "Receiver2-$RUN_ID-$TS" 0.00)"
echo "poor=$POOR receiver-1=$R1 receiver-2=$R2"
echo "sending both requests at $(date '+%H:%M:%S.%N' | cut -c1-12)"
( transfer_req "$POOR" "$R1" 80.00 "race-A-$RUN_ID-$TS" "$TMP/raceA.json" >"$TMP/raceA.code" ) &
PA=$!
( transfer_req "$POOR" "$R2" 80.00 "race-B-$RUN_ID-$TS" "$TMP/raceB.json" >"$TMP/raceB.code" ) &
PB=$!
wait "$PA" "$PB"
echo "Request A (-> receiver-1): HTTP $(cat "$TMP/raceA.code")  $(cat "$TMP/raceA.json")"
echo "Request B (-> receiver-2): HTTP $(cat "$TMP/raceB.code")  $(cat "$TMP/raceB.json")"
echo "Final poor balance: $(balance_of "$POOR") (expected 20.00, never negative)"
sql "SELECT count(*) AS posted_transfers_from_poor FROM transfers WHERE from_account='$POOR';"

step "Done ($(now))"
echo "Log: $LOG"
