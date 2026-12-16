#!/usr/bin/env bash
# Snapshot of cluster membership and per-tablet Raft leaders (for the report / slide 8).
source "$(dirname "$0")/common.sh"
start_log leaders_now
step "Membership"
membership
step "Masters"
yb_admin list_all_masters
step "Per-tablet leaders"
leaders accounts transfers ledger_entries files backup_jobs
step "Done ($(now))"
echo "Log: $LOG"
