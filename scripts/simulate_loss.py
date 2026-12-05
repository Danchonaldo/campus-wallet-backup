import os
import sys
import boto3
from botocore.exceptions import ClientError

file_key = sys.argv[1]
bucket = os.environ["S3_BUCKET"]
s3 = boto3.client("s3",
                  endpoint_url=os.getenv("S3_ENDPOINT_URL") or "http://localhost:9000")

# Safety checks: only an original may be deleted, and only when its backup exists.
# Uploads use the same layout under both prefixes:
#   originals/<RUN_ID>/<file_id>/<name>  ->  backups/<RUN_ID>/<file_id>/<name>
# (wallet receipts use a different original key and are not covered here).
if not file_key.startswith("originals/"):
    sys.exit(f"Refusing: {file_key} is not under originals/")
backup_key = "backups/" + file_key[len("originals/"):]
try:
    s3.head_object(Bucket=bucket, Key=backup_key)
except ClientError:
    sys.exit(f"Refusing: no backup object at {backup_key}")

s3.delete_object(Bucket=bucket, Key=file_key)
print(f"Deleted original object for the recovery exercise: {file_key}")
print(f"Backup kept: {backup_key}")
