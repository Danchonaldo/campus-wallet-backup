# Campus Wallet — File Backup and Recovery: Endterm Summary

Student: Daniyar Kekilbayev (ID s23067549) · RUN_ID: CWFB-DANIYAR-RUN01 · Repository: https://github.com/Danchonaldo/campus-wallet-backup · Tag: `endterm-pre-defense`

## 1. Architecture

One Docker Compose stack on my machine:

- **api** (FastAPI) — upload, catalogue, download, restore; mutating routes need `X-Admin-Token`.
- **yb1** (YugabyteDB 2026.1.3.2-b1, one node) — tables `files` (catalogue) and `backup_jobs` (work queue).
- **minio** — S3-compatible object store; one private bucket `S3_BUCKET`.
- **backup-worker-1** — claims backup jobs, copies and verifies objects.

S3 keys inside the bucket:

| Prefix | Key | Written by |
|---|---|---|
| `originals/` | `originals/<RUN_ID>/<file_id>/<filename>` | API on upload |
| `backups/` | `backups/<RUN_ID>/<file_id>/<filename>` | worker after verification |
| `restored/` | `restored/<RUN_ID>/<file_id>/<filename>` | API on restore |

`RUN_ID` separates my runs; the UUID `file_id` makes every upload unique, so two files called
`sample.txt` never overwrite each other.

## 2. Upload and backup flow

1. `POST /files` checks the token (401), filename (422), empty file (422) and 5 MiB limit (413).
2. The API computes SHA-256 while writing the object to `originals/`, then inserts the catalogue
   row (`status=UPLOADED`, size, sha256, key, RUN_ID) and a `PENDING` backup job in one
   transaction. If the insert fails, the object is deleted again.
3. The worker claims one job with a single `UPDATE … RETURNING` that takes a `PENDING` job or a
   `RUNNING` job whose lease expired, sets `worker_id`, `lease_until` and `attempts+1`.
4. It downloads the original and compares its SHA-256 with the catalogue, copies it to
   `backups/`, downloads the backup and compares again.
5. Only if both match: job `VERIFIED`, file `BACKED_UP` with `backup_key`. The completion
   `UPDATE` requires `worker_id = me AND status = RUNNING`, so a worker that lost its lease cannot
   finish the job twice. A failure goes back to `PENDING` (≤ 3 attempts, then `FAILED`).

## 3. Loss and restore flow

1. `scripts/simulate_loss.py` deletes only a key under `originals/`, and only when the matching
   `backups/` object exists. `aws s3api head-object` then fails; `download/original` returns 404.
2. `POST /files/{id}/restore` requires job `VERIFIED` (else 409), copies the backup to
   `restored/`, downloads it, compares SHA-256 with the catalogue, and sets `status=RESTORED`.
3. I download `restored-copy.txt` and compare: `sha256sum` hashes are equal and `cmp` prints
   `RESTORE TEST PASSED`.

## 4. Actual test results (from `evidence/run_20261206T225438/endterm_log.txt`, 2026-12-06 22:54–22:55 UTC+05:00)

| Check | Result |
|---|---|
| `/health` | `status=ok`, run_id = CWFB-DANIYAR-RUN01 |
| Upload | file_id `718aef51-5127-46d3-b8a3-4cebd2e24cfe`, sha256 `84a3ac5f…54893e4f`, 48 bytes |
| Catalogue | file `BACKED_UP`, job `VERIFIED`, attempts 1, worker `worker-1` |
| sample.txt vs backup-copy.txt | identical sha256 `84a3ac5f…54893e4f` |
| Anonymous GET object / LIST bucket | HTTP 403 / HTTP 403 |
| After deletion | head-object 404 Not Found; download/original HTTP 404 |
| Restore | status `RESTORED`, key `restored/CWFB-DANIYAR-RUN01/718aef51…/sample.txt` |
| sample.txt vs restored-copy.txt | identical sha256; `cmp` → `RESTORE TEST PASSED` |
| `pytest` file tests | 2 passed in 1.70 s |

## 5. Limitations

- One database node and one MinIO on one host: protects against losing an object, not against
  losing the machine or its disk. Docker volumes are not backups.
- Files are read fully into memory (5 MiB limit); no multipart upload.
- `ADMIN_TOKEN` is one shared secret; the app uses the MinIO root credentials, not a
  least-privilege access key.
- Only a missing/corrupted original is covered; a corrupted backup is detected (restore stops
  with 500) but there is no second backup copy.

Final project plan: wallet accounts and atomic transfers with double-entry ledger, deterministic
JSON receipts backed up by the same worker, three YugabyteDB nodes, a second worker with lease
recovery, Raft failure experiments and load tests.

## 6. Contributions and AI disclosure

Base code: the course reference implementation (lab Part C). My changes (see README table and
Git history): idempotent replay returns 200, unsafe filenames rejected, 404 for missing objects,
safe `simulate_loss.py`, ports bound to 127.0.0.1, evidence script, new invalid-request test.
An AI assistant (Claude) helped review the code and draft these changes, this summary and the
slides; I ran every test myself and can explain every line.
