# Campus Wallet, Receipt Backup and Recovery

CSS4004 Distributed and Cloud Computing reference project.

This repository combines two assessments in one system:

- **Endterm pre-defense (40 points):** file upload, S3 catalogue metadata, SHA-256 verification, backup, simulated original loss, and restore.
- **Final project (100 points):** atomic campus-wallet transfers, double-entry ledger entries, deterministic JSON receipts, receipt backup, three YugabyteDB nodes, two backup workers, lease recovery, Raft failure experiments, and a full local Docker Compose deployment.

## Architecture

FastAPI writes wallet and catalogue data to YugabyteDB YSQL. Ordinary uploads and generated wallet receipts are stored in MinIO, a self-hosted S3-compatible object store running on your own machine, under `originals/`. Backup workers copy objects to `backups/`, download them again, and compare SHA-256 hashes before marking jobs `VERIFIED`. Restore copies a verified backup to `restored/` and verifies the restored bytes.

A wallet transaction and its pending receipt metadata commit together in YugabyteDB. Receipt generation and S3 upload happen afterward in a worker. The receipt key and JSON content are deterministic, so retries do not create another financial transaction. Do not claim that YugabyteDB and S3 commit atomically.

## Prerequisites

- Python 3.12
- Docker with Docker Compose
- AWS CLI (used as an S3-compatible client for your local MinIO)
- A local MinIO object store (one Docker container in the Compose file, no cloud account needed)
- At least 8 GB free RAM for the final three-node local cluster
- Git

## Local endterm setup

1. Copy `.env.example` to `.env`.
2. Replace `RUN_ID`, `ADMIN_TOKEN`, `S3_BUCKET`, and the MinIO credential placeholders. Never commit `.env`.
3. Start MinIO and create the bucket using the commands in the lab tutorial (A1).
4. Start one database node, the API, and one worker:

```bash
docker compose up -d yb1
until docker compose exec yb1 postgres/bin/pg_isready -U yugabyte -h yb1; do sleep 2; done
docker compose up --build -d api backup-worker-1
docker compose ps
curl http://localhost:8000/health
```

The health response must contain your own `RUN_ID`.

## Final cluster setup

Set the multi-host connection string in `.env`:

```text
DATABASE_URL=postgresql://yugabyte:yugabyte@yb1:5433,yb2:5433,yb3:5433/yugabyte?target_session_attrs=any
```

Then start the remaining database nodes and second worker:

```bash
docker compose --profile cluster up -d yb2 yb3
docker compose --profile cluster up -d --build api backup-worker-1 backup-worker-2
```

Check membership through `yb_servers()`. Inspect Raft leadership in the YugabyteDB tablet UI. Leadership is per tablet; there is not one global database leader.

## Main API routes

| Method | Route | Purpose |
|---|---|---|
| GET | `/health` | Check YugabyteDB, MinIO (S3), and `RUN_ID` |
| POST | `/accounts` | Create a wallet account |
| GET | `/accounts` | List accounts for the current run |
| POST | `/transfers` | Make an idempotent atomic transfer |
| GET | `/transfers/{transfer_id}` | Read a transfer and receipt metadata |
| GET | `/ledger/{transfer_id}` | Read its DEBIT and CREDIT entries |
| POST | `/files` | Upload an ordinary file |
| GET | `/files` | List catalogue records for the current run |
| GET | `/files/{file_id}` | Read file and backup-job status |
| GET | `/files/{file_id}/download/{copy_kind}` | Download `original`, `backup`, or `restored` |
| POST | `/files/{file_id}/restore` | Restore from a verified backup |

Mutating routes require `X-Admin-Token`. Transfers also require a unique `Idempotency-Key` containing 3–100 characters.

## Integration tests

Run tests only against your own environment and test `RUN_ID`:

```bash
docker compose exec api pytest -q tests/test_integration.py
```

For the short endterm defense, run only:

```bash
docker compose exec api pytest -q tests/test_integration.py::test_upload_backup_loss_and_restore
```

The recovery test deletes only the original object in MinIO. Never delete the backup during the loss exercise.

## Endterm evidence in one command

With the stack running (A1–A2 done, bucket created), run from the repository root
(Windows: Git Bash or WSL):

```bash
bash scripts/endterm_evidence.sh
```

It executes the tutorial commands for A3 (upload, wait for `BACKED_UP`/`VERIFIED`, list and
hash the S3 objects), checks that anonymous requests to MinIO are denied, runs A4 (delete only
the original, failed `head-object`, restore, `sha256sum`, `cmp` → `RESTORE TEST PASSED`) and the
A5 file tests, and saves the raw output to `evidence/run_<timestamp>/endterm_log.txt`.
Copy the values from that log into `evidence/run_manifest.txt`, the report and the slides.

## Changes compared with the Part C reference code

Small, separate commits, each covered by a test:

| Commit | Change | Why |
|---|---|---|
| `fix: idempotent replay … 200` | `POST /transfers` with a repeated `Idempotency-Key` returns 200 | the reference route always answered 201, so `test_wallet_transfer_and_idempotency` failed |
| `feat: reject unsafe upload filenames` | `/`, `\`, `..`, empty or >200-char filenames → 422; new `test_invalid_file_requests_fail_clearly` | the filename is part of the S3 key; rubric asks that invalid requests fail clearly |
| `fix: download of a missing object returns 404` | after the loss exercise `download/original` answers 404 with a message | the reference returned an unhandled 500 |
| `feat(A4): simulate_loss refuses …` | deletes only keys under `originals/` and only if the matching `backups/` object exists | "original deleted safely" — the backup can't be deleted by mistake |
| `security: bind published ports to 127.0.0.1` | MinIO, YSQL and API are reachable only from this machine | README rule: do not expose 5433/9000/15433 |
| `feat(evidence): …endterm_evidence.sh` | runs A3–A5 and saves raw output | evidence and manifest requirements (Part D1) |
| `fix(wallet): retry transfer on serialization conflict` | the transfer transaction is retried up to 3 times on SQLSTATE 40001/deadlock; new `test_last_balance_race_cannot_overdraw` | under YugabyteDB the losing request of the last-balance race could get a 500; now it re-reads the balance and gets 409 |
| `feat(load): count timeouts as errors` | `load_transfers.py` records timeouts/connection errors as status 0 and prints status counts | during a node-failure test one timeout used to crash the whole workload |
| `feat(final): evidence scripts for B1–B9` | `scripts/final/*.sh` run the tutorial steps and save raw logs | real, reproducible evidence for every final-project step |

## Final project: evidence scripts (B1–B9)

Every step of Part B has a script in `scripts/final/`. Each one runs the tutorial commands,
prints what it observes and saves the raw output to `evidence/final/<step>_<timestamp>.log`.
Non-secret IDs (account, transfer, receipt UUIDs) are shared between steps in
`evidence/final/state.env`. Run them in Git Bash (Windows) or any bash, from the repository root,
with the endterm stack running.

| Script | Lab step | What it proves |
|---|---|---|
| `b1_cluster.sh` | B1 | yb2/yb3 join yb1 (`yb_servers()` = 3), multi-host `DATABASE_URL`, worker-2 started, per-tablet leaders listed |
| `b2_b3_wallet.sh` | B2, B3 | atomic transfer, balances ±25.00, one DEBIT + one CREDIT; same key returns the same transfer; 80+80 race on 100.00 → one 201, one 409, balance 20.00 |
| `b4_receipt.sh` | B4 | receipt JSON with RUN_ID + ledger; original = backup hash; rebuilt receipt has the catalogue hash (deterministic) |
| `b5_lease.sh` | B5 | the worker that claimed a job is killed mid-job; after the 15 s lease the other worker reclaims it, attempts = 2, VERIFIED |
| `b6_raft.sh` | B6 | one node down during a workload; two nodes down (writes fail, no fake success); recovery; totals unchanged |
| `b7_reconcile.sh` | B7 | total balance per RUN_ID, zero unbalanced transfers, full integration suite |
| `b8_deploy.sh` | B8 | clean checkout of tag `final-release`, `--profile cluster up -d --build`, 7 services, volumes, redeploy keeps data, smoke tests |
| `b9_load.sh` | B9 | 1 / 5 / 10 concurrent clients × 50 requests, results in `evidence/final/b9_load_results.txt` |

```bash
bash scripts/final/run_b1_to_b7.sh     # B1 → B7 in order, ~15 minutes
git push origin main --tags            # final-release tag must be on GitHub for B8
bash scripts/final/b8_deploy.sh
bash scripts/final/b9_load.sh
```

## Deployment guide (local, Docker Compose)

1. Install Docker Desktop (≥ 8 GB free RAM for the full stack), Git and AWS CLI v2.
2. Clean checkout of the release: `git clone --branch final-release https://github.com/Danchonaldo/campus-wallet-backup.git`
3. `cp .env.example .env` and set your own `RUN_ID`, `ADMIN_TOKEN`, `S3_BUCKET`, MinIO credentials
   (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`) and the multi-host `DATABASE_URL` shown above.
   `.env` is git-ignored and never committed.
4. First start only: `docker compose up -d minio`, create the bucket with
   `aws s3api create-bucket --bucket "$S3_BUCKET" --endpoint-url http://localhost:9000` and enable
   versioning. On Docker Desktop for Windows give each new YugabyteDB volume to the `yugabyte` user once:
   `MSYS_NO_PATHCONV=1 docker compose --profile cluster run --rm --no-deps --user root --entrypoint chown yb1 -R yugabyte /home/yugabyte/yb_data` (same for yb2, yb3).
5. `docker compose --profile cluster up -d --build` — yb1, yb2, yb3, minio, api, backup-worker-1, backup-worker-2.
6. Check: `docker compose --profile cluster ps` (7 services), `curl http://localhost:8000/health` (your RUN_ID).
7. Redeploy: `docker compose --profile cluster down` then `up -d`; named volumes `yb1-data`, `yb2-data`,
   `yb3-data`, `minio-data` keep the catalogue, wallet and objects.

All ports are bound to `127.0.0.1`; MinIO, the database and the workers talk over the private Compose network.

## Load test

Set `SENDER_ID` and `RECEIVER_ID` to funded accounts with enough balance for every request. Use small transfers and unique idempotency keys:

```bash
export API_URL=http://localhost:8000
export SENDER_ID='your-sender-uuid'
export RECEIVER_ID='your-receiver-uuid'
export REQUEST_COUNT=50
export CONCURRENCY=5
docker compose exec -e API_URL -e ADMIN_TOKEN -e SENDER_ID -e RECEIVER_ID \
-e REQUEST_COUNT -e CONCURRENCY \
api python scripts/load_transfers.py
```

Run load tests only against your own local deployment. Save raw output for the report.

## Evidence and submission

Keep these directories in your repository:

- `evidence/`: run manifest, raw test output, SQL results, checksum comparisons, deployment identifiers, and failure experiment records.
- `report/`: concise endterm summary or final report.
- `slides/`: five endterm slides or 10–12 final slides.

Every final screenshot and report must be traceable to the same `RUN_ID` and Git commit. Do not invent successful writes during quorum loss or copy performance values from another run.

## Deployment summary

Deploy the same Compose file from your final Git tag on your own machine with docker compose --profile cluster up -d --build and the settings from .env. The MinIO object store ships in the same Compose stack, so no extra services are needed; keep strong MinIO credentials in .env and never commit them. Everything stays local: the API listens on http://localhost:8000, MinIO on http://localhost:9000, and the database and workers communicate over the private Compose network.

Persistent Docker volumes are not backups. The three database containers on one host demonstrate container/process failure, not host-level high availability.

## Security and integrity rules

- Never commit credentials, tokens, private keys, or `.env`.
- Do not expose ports 5433, 7000, 9000, or 15433 publicly.
- Keep the stack local: do not forward or expose its ports beyond your own machine.
- Recover the cluster fully between destructive experiments.
- Record software versions and disclose AI assistance.
- You must understand and be able to modify every part of the submitted code.

The source is syntax-checked reference code. Each student must run their own integration, recovery, failure, and deployment tests and submit actual results.

## AI assistance and sources

The application code is the course reference implementation (Part C of the lab tutorial).
An AI assistant (Claude, Anthropic) helped me review it, write the small changes listed above,
the evidence scripts (endterm and final B1–B9), the transfer retry fix, the summary, the report and the slides. I ran and tested every change myself and can
explain and modify every file. Sources: the lab tutorial; FastAPI, psycopg 3, boto3, MinIO and
YugabyteDB documentation.
