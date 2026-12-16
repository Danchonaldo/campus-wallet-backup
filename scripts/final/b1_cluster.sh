#!/usr/bin/env bash
# B1 — expand YugabyteDB to three nodes, switch DATABASE_URL to all three, start worker-2.
source "$(dirname "$0")/common.sh"
start_log b1_cluster

step "Before: cluster membership"
membership

step "Prepare yb2/yb3 data volumes (Docker creates them root-owned; yugabyted runs as user yugabyte)"
for n in yb2 yb3; do
  docker compose --profile cluster run --rm --no-deps --user root --entrypoint chown "$n" \
    -R yugabyte /home/yugabyte/yb_data
  echo "$n volume ownership fixed"
done

step "Start yb2 and yb3 ($(now))"
docker compose --profile cluster up -d yb2 yb3
for i in $(seq 1 72); do
  c="$(node_count)"; echo "$(now) nodes in yb_servers(): $c"
  [ "$c" = "3" ] && break
  sleep 5
done

step "After: cluster membership"
membership
docker compose exec -T yb1 bin/yugabyted status --base_dir=/home/yugabyte/yb_data | tr -d '\r' || true
timeout 40 docker compose exec -T yb1 bin/yb-admin -master_addresses "$MASTERS" list_all_masters | tr -d '\r' || true
timeout 40 docker compose exec -T yb1 bin/yb-admin -master_addresses "$MASTERS" list_all_tablet_servers | tr -d '\r' || true

step "DATABASE_URL -> all three SQL endpoints"
set_env DATABASE_URL 'postgresql://yugabyte:yugabyte@yb1:5433,yb2:5433,yb3:5433/yugabyte?target_session_attrs=any'
grep '^DATABASE_URL' .env

step "Rebuild api and start both workers with the cluster profile"
docker compose --profile cluster up -d --build api backup-worker-1 backup-worker-2
wait_health
docker compose --profile cluster ps

step "Per-tablet Raft leaders (each tablet has its own leader)"
leaders accounts transfers ledger_entries files backup_jobs

step "Done ($(now))"
echo "Log: $LOG"
