# Shared helpers for the final-project evidence scripts (B1–B9).
# Sourced by scripts/final/b*.sh — not run directly.
# Works in Git Bash on Windows, macOS and Linux. Host Python is not required:
# JSON is parsed by Python inside the api container.
set -euo pipefail

cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
set -a; source .env; set +a
: "${RUN_ID:?}" "${ADMIN_TOKEN:?}" "${S3_BUCKET:?}"

API="${API_URL:-http://localhost:8000}"
S3="${S3_ENDPOINT_URL:-http://localhost:9000}"
MASTERS="yb1:7100,yb2:7100,yb3:7100"   # all masters: after a restart the leader may be on yb2/yb3
export MSYS_NO_PATHCONV=1          # Git Bash: keep /home/... paths for containers as they are
# WSL bash (what `bash` starts from PowerShell) sees the Windows AWS CLI only as aws.exe
if ! command -v aws >/dev/null 2>&1 && command -v aws.exe >/dev/null 2>&1; then
  aws() { aws.exe "$@"; }
  # pass the MinIO credentials from WSL to the Windows aws.exe
  export WSLENV="AWS_ACCESS_KEY_ID:AWS_SECRET_ACCESS_KEY:AWS_DEFAULT_REGION${WSLENV:+:$WSLENV}"
fi

EVID="evidence/final"
mkdir -p "$EVID"
STATE="$EVID/state.env"           # non-secret IDs shared between steps (account/transfer UUIDs)
touch "$STATE"
set -a; source "$STATE"; set +a
TMP="$(mktemp -d)"

start_log() {
  LOG="$EVID/$1_$(date +%Y%m%dT%H%M%S).log"
  exec > >(tee "$LOG") 2>&1
  echo "Step:        $1"
  echo "RUN_ID:      $RUN_ID"
  echo "Started:     $(date '+%Y-%m-%d %H:%M:%S %z')"
  echo "Git commit:  $(git rev-parse HEAD 2>/dev/null || echo n/a)"
}
step() { printf '\n========== %s ==========\n' "$*"; }
now()  { date '+%H:%M:%S'; }

# --- SQL through yb1 ---------------------------------------------------------
sql()  { docker compose exec -T yb1 bin/ysqlsh -h yb1 -U yugabyte -d yugabyte -c "$1" | tr -d '\r'; }
sqlv() { docker compose exec -T yb1 bin/ysqlsh -h yb1 -U yugabyte -d yugabyte -tA -c "$1" | tr -d '\r'; }
# sqlt: same as sql, but gives up after ~20 s (used while DB nodes are down; `timeout` cannot
# stop docker.exe from Git Bash on Windows, so the limits are set inside the database client)
sqlt() { docker compose exec -T -e PGCONNECT_TIMEOUT=10 -e PGOPTIONS='-c statement_timeout=20000' \
  yb1 bin/ysqlsh -h yb1 -U yugabyte -d yugabyte -c "$1" 2>&1 | tr -d '\r' || echo "(query failed or timed out)"; }
membership() { sql "SELECT host,port,node_type,cloud,region,zone FROM yb_servers() ORDER BY host;"; }
node_count() { docker compose exec -T -e PGCONNECT_TIMEOUT=10 -e PGOPTIONS='-c statement_timeout=15000' \
  yb1 bin/ysqlsh -h yb1 -U yugabyte -d yugabyte -tA -c "SELECT count(*) FROM yb_servers();" 2>/dev/null | tr -d '\r' || echo 0; }
yb_admin() { docker compose exec -T yb1 bin/yb-admin -master_addresses "$MASTERS" -timeout_ms 15000 "$@" 2>&1 | tr -d '\r' || echo "(yb-admin failed or timed out)"; }
leaders() {   # per-tablet Raft leader for each wallet table
  for t in "$@"; do
    echo "--- tablets of $t ---"
    yb_admin list_tablets ysql.yugabyte "$t"
  done
  echo "--- tablet servers (map Leader-UUID / IP to yb1/yb2/yb3) ---"
  yb_admin list_all_tablet_servers
  for n in yb1 yb2 yb3; do
    ip="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' \
      "$(docker compose ps -q "$n" 2>/dev/null)" 2>/dev/null || true)"
    echo "$n -> ${ip:-stopped}"
  done
}

# --- JSON / API --------------------------------------------------------------
jget() { docker compose exec -T api python -c \
  "import sys,json; d=json.load(sys.stdin); print(eval('d'+sys.argv[1]))" "$1" | tr -d '\r'; }
pretty() { docker compose exec -T api python -c \
  "import sys,json; print(json.dumps(json.load(sys.stdin), indent=2))" | tr -d '\r'; }
wait_health() {
  for i in $(seq 1 120); do
    curl -s -m 5 "$API/health" | grep -q '"ok"' && { curl -s "$API/health"; echo; return 0; }
    sleep 2
  done
  echo "API did not become healthy"; return 1
}
account_by_name() {   # prints account_id for an owner_name, or nothing
  curl -s -m 20 "$API/accounts" | docker compose exec -T api python -c \
    "import sys,json; n=sys.argv[1]; print(next((a['account_id'] for a in json.load(sys.stdin) if a['owner_name']==n),''))" "$1" | tr -d '\r'
}
balance_of() {
  curl -s -m 20 "$API/accounts" | docker compose exec -T api python -c \
    "import sys,json; i=sys.argv[1]; print(next((a['balance'] for a in json.load(sys.stdin) if a['account_id']==i),''))" "$1" | tr -d '\r'
}
ensure_account() {    # ensure_account NAME BALANCE -> prints account_id (creates it once)
  local id; id="$(account_by_name "$1")"
  if [ -z "$id" ]; then
    curl -s -m 20 -X POST "$API/accounts" -H "X-Admin-Token: $ADMIN_TOKEN" \
      -H 'Content-Type: application/json' \
      -d '{"owner_name":"'"$1"'","initial_balance":"'"$2"'"}' >"$TMP/acc.json"
    id="$(jget "['account_id']" <"$TMP/acc.json")"
  fi
  echo "$id"
}
transfer_req() {      # transfer_req FROM TO AMOUNT KEY OUTFILE -> prints HTTP code
  curl -s -m "${TRANSFER_TIMEOUT:-30}" -o "$5" -w '%{http_code}' -X POST "$API/transfers" \
    -H "X-Admin-Token: $ADMIN_TOKEN" -H "Idempotency-Key: $4" -H 'Content-Type: application/json' \
    -d '{"from_account":"'"$1"'","to_account":"'"$2"'","amount":"'"$3"'"}' || true
}
wait_receipt() {      # wait until a transfer's receipt is BACKED_UP
  for i in $(seq 1 60); do
    curl -s "$API/transfers/$1" >"$TMP/t.json"
    if grep -q '"status":"RECEIPT_READY"' "$TMP/t.json" && grep -q '"BACKED_UP"' "$TMP/t.json"; then
      return 0; fi
    sleep 1
  done
  echo "receipt not BACKED_UP within 60 s"; return 1
}
workload() {          # workload REQUESTS CONCURRENCY -> one result line (inside the api container)
  docker compose exec -T -e SENDER_ID="$LOAD_SENDER_ID" -e RECEIVER_ID="$LOAD_RECEIVER_ID" \
    -e REQUEST_COUNT="$1" -e CONCURRENCY="$2" -e API_URL=http://localhost:8000 \
    api python scripts/load_transfers.py | tr -d '\r'
}
save_state() {
  grep -v "^$1=" "$STATE" >"$TMP/state" || true
  echo "$1=$2" >>"$TMP/state"; cp "$TMP/state" "$STATE"; export "$1=$2"
}
set_env() {           # set_env KEY VALUE in .env (and in this shell)
  if grep -q "^$1=" .env; then sed -i "s|^$1=.*|$1=$2|" .env; else printf '\n%s=%s\n' "$1" "$2" >>.env; fi
  export "$1=$2"
}
sha() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
