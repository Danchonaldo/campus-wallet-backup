#!/usr/bin/env bash
# B8 — deploy the full stack locally from a clean checkout of the final-release tag,
# prove the data survives a redeploy, and run smoke tests.
# Run it from the working repository folder. The clean checkout is created next to it.
source "$(dirname "$0")/common.sh"
start_log b8_deploy
TAG="${TAG:-final-release}"
REPO_URL="$(git remote get-url origin)"
PROJECT="$(basename "$(pwd)")"          # same Compose project name -> same named volumes
DEST="../campus-wallet-final-$(date +%Y%m%d%H%M%S)"
counts() { sql "SELECT (SELECT count(*) FROM accounts WHERE run_id='$RUN_ID') AS accounts,
  (SELECT count(*) FROM transfers WHERE run_id='$RUN_ID') AS transfers,
  (SELECT count(*) FROM files WHERE run_id='$RUN_ID') AS files,
  (SELECT sum(balance) FROM accounts WHERE run_id='$RUN_ID') AS total_balance;"; }
wait_cluster() {
  for i in $(seq 1 90); do
    c="$( (cd "$DEST" && timeout 20 docker compose exec -T yb1 bin/ysqlsh -h yb1 -U yugabyte -d yugabyte -tA \
          -c 'SELECT count(*) FROM yb_servers();' 2>/dev/null) | tr -d '\r' || true)"
    echo "$(now) nodes: ${c:-?}"; [ "$c" = "3" ] && return 0; sleep 5
  done; return 1
}

step "Tag $TAG on GitHub"
git ls-remote --tags origin "$TAG" | grep -q "$TAG" || { echo "Tag $TAG is not on GitHub yet: push it first"; exit 1; }
git ls-remote --tags origin "$TAG"

step "Data before redeploy (current stack)"
counts

step "Clean checkout of $TAG into $DEST"
git clone --quiet --branch "$TAG" "$REPO_URL" "$DEST"
git -C "$DEST" log -1 --format='%H %ad %s' --date=iso
DEPLOY_COMMIT="$(git -C "$DEST" rev-parse HEAD)"
cp .env "$DEST/.env"                                   # real settings stay out of Git
echo "COMPOSE_PROJECT_NAME=$PROJECT" >>"$DEST/.env"    # reuse the same persistent volumes
echo ".env copied (not committed); COMPOSE_PROJECT_NAME=$PROJECT"
if (cd "$DEST" && git check-ignore -q .env); then echo ".env is git-ignored in the checkout"; else echo "WARNING: .env is not git-ignored"; fi

step "Stop the stack from the working folder (volumes are kept)"
docker compose --profile cluster down

step "Deploy from the clean checkout: docker compose --profile cluster up -d --build"
(cd "$DEST" && docker compose --profile cluster up -d --build)
wait_cluster || true
(cd "$DEST" && docker compose --profile cluster up -d)   # make sure api/workers are up after the DB
wait_health
(cd "$DEST" && docker compose --profile cluster ps)
echo "Running services: $( (cd "$DEST" && docker compose --profile cluster ps --services --status running) | tr -d '\r' | wc -l) of 7"

step "Persistent volumes"
docker volume ls --format '{{.Name}}' | grep "^${PROJECT}_" || true
counts

step "Redeploy: down, then up again (data must survive)"
(cd "$DEST" && docker compose --profile cluster down && docker compose --profile cluster up -d)
wait_cluster || true
wait_health
counts

step "Smoke test: transfer + receipt backup"
TRANSFER_TIMEOUT=60 code="$(transfer_req "$SENDER_ID" "$RECEIVER_ID" 1.00 "deploy-smoke-$(date +%s)" "$TMP/s.json")"
echo "transfer HTTP $code"; pretty <"$TMP/s.json"
SMOKE_TID="$(jget "['transfer_id']" <"$TMP/s.json")"
wait_receipt "$SMOKE_TID" && echo "receipt BACKED_UP:" && pretty <"$TMP/t.json"

step "Smoke test: upload, delete original, restore (endterm workflow, run in the checkout)"
(cd "$DEST" && bash scripts/endterm_evidence.sh) || echo "endterm smoke test FAILED"
latest="$(ls -d "$DEST"/evidence/run_* | tail -1)"
mkdir -p "$EVID/b8_smoke_endterm" && cp -r "$latest"/. "$EVID/b8_smoke_endterm/"
echo "copied $latest -> $EVID/b8_smoke_endterm"

step "Compose logs excerpt"
(cd "$DEST" && docker compose --profile cluster logs --tail=8 api backup-worker-1 backup-worker-2 | tr -d '\r')

save_state DEPLOY_DIR "$DEST"; save_state DEPLOY_COMMIT "$DEPLOY_COMMIT"
step "Done ($(now)) — deployed commit $DEPLOY_COMMIT from $DEST"
echo "Log: $LOG"
