#!/usr/bin/env bash
# B4 — inspect the deterministic receipt, its original and verified backup in MinIO.
source "$(dirname "$0")/common.sh"
start_log b4_receipt
: "${TRANSFER_ID:?run b2_b3_wallet.sh first}"
OUT="$EVID/b4_receipt"; mkdir -p "$OUT"

step "Transfer and its receipt record"
curl -s "$API/transfers/$TRANSFER_ID" | tee "$TMP/t.json" | pretty
RECEIPT_FILE_ID="$(jget "['receipt']['file_id']" <"$TMP/t.json")"
echo "RECEIPT_FILE_ID=$RECEIPT_FILE_ID"

step "File catalogue entry and backup job"
curl -s "$API/files/$RECEIPT_FILE_ID" | tee "$TMP/f.json" | pretty
CAT_SHA="$(jget "['file']['sha256']" <"$TMP/f.json")"

step "Download original and backup copies, compare hashes"
curl -sL "$API/files/$RECEIPT_FILE_ID/download/original" -o "$OUT/receipt-original.json"
curl -sL "$API/files/$RECEIPT_FILE_ID/download/backup" -o "$OUT/receipt-backup.json"
sha "$OUT/receipt-original.json" "$OUT/receipt-backup.json"
echo "catalogue sha256: $CAT_SHA"
cmp "$OUT/receipt-original.json" "$OUT/receipt-backup.json" && echo "original == backup: IDENTICAL"

step "Receipt content (RUN_ID, transfer, sender, receiver, amount, two ledger entries)"
cat "$OUT/receipt-original.json"; echo

step "Determinism: rebuild the receipt from the ledger and hash it again"
docker compose exec -T -e TID="$TRANSFER_ID" api python - <<'PY' | tr -d '\r'
import hashlib, json, os, httpx
base = "http://localhost:8000"; tid = os.environ["TID"]
t = httpx.get(f"{base}/transfers/{tid}").json()
entries = httpx.get(f"{base}/ledger/{tid}").json()
receipt = {"run_id": t["run_id"], "transfer_id": t["transfer_id"],
           "from_account": t["from_account"], "to_account": t["to_account"],
           "amount": t["amount"],
           "ledger": [{"account_id": e["account_id"], "direction": e["direction"],
                       "amount": e["amount"]} for e in entries]}
data = json.dumps(receipt, sort_keys=True, indent=2).encode()
print("rebuilt sha256:  ", hashlib.sha256(data).hexdigest())
print("catalogue sha256:", t["receipt"]["sha256"])
print("DETERMINISTIC:", hashlib.sha256(data).hexdigest() == t["receipt"]["sha256"])
PY

step "Objects in MinIO"
# listed from inside the api container (boto3), so the host needs no AWS CLI
docker compose exec -T -e TID="$TRANSFER_ID" -e FID="$RECEIPT_FILE_ID" api python - <<'PY' | tr -d '\r'
import os
from app.storage import s3
from app.config import settings
for prefix in (f"originals/{settings.run_id}/receipts/{os.environ['TID']}.json",
               f"backups/{settings.run_id}/{os.environ['FID']}/"):
    for o in s3.list_objects_v2(Bucket=settings.s3_bucket, Prefix=prefix).get("Contents", []):
        print(o["LastModified"].strftime("%Y-%m-%d %H:%M:%S"), o["Size"], o["Key"])
PY

step "Done ($(now))"
echo "Log: $LOG"
