#!/usr/bin/env bash
# Runs B1, B2+B3, B4, B5, B6, B7 one after another. Each step writes its own log
# into evidence/final/. Stops at the first step that fails.
set -euo pipefail
cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
# Optional argument: start from a later step, e.g.  bash scripts/final/run_b1_to_b7.sh b4_receipt
START="${1:-b1_cluster}"; started=no
for s in b1_cluster b2_b3_wallet b4_receipt b5_lease b6_raft b7_reconcile; do
  [ "$s" = "$START" ] && started=yes
  [ "$started" = yes ] || continue
  echo; echo "################ $s ################"
  bash "scripts/final/$s.sh"
done
echo; echo "All steps B1–B7 finished. Logs: evidence/final/"
