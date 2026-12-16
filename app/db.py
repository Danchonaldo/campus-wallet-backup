import time
from pathlib import Path
import psycopg
from psycopg.rows import dict_row
from .config import settings

def connect():
    return psycopg.connect(settings.database_url, row_factory=dict_row)

def init_db(attempts=10):
    # The API and both workers start together and all run this idempotent schema.
    # On an empty YugabyteDB cluster their DDL can conflict (SQLSTATE 40001), so retry.
    schema = Path(__file__).with_name("schema.sql").read_text()
    for attempt in range(1, attempts + 1):
        try:
            with connect() as conn:
                with conn.cursor() as cur:
                    cur.execute(schema)
                conn.commit()
            return
        except (psycopg.errors.SerializationFailure, psycopg.errors.DeadlockDetected):
            if attempt == attempts:
                raise
            time.sleep(0.5 * attempt)

def money(value):
    return f"{value:.2f}"
