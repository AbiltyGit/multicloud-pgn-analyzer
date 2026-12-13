import os
import re
import hashlib
from datetime import datetime, timezone
import functions_framework
from google.cloud import storage, firestore, secretmanager

storage_client = storage.Client()
db = firestore.Client()
sm_client = secretmanager.SecretManagerServiceClient()


def get_secret_salt() -> str:
    secret_name = os.environ.get("ANALYZER_SALT_SECRET_ID")
    if not secret_name:
        return "default-salt"
    resp = sm_client.access_secret_version(request={"name": secret_name})
    return resp.payload.data.decode("utf-8").strip()


def parse_pgn(text: str) -> dict:
    headers = dict(re.findall(r'^\[(\w+)\s+"(.*)"\]', text, re.MULTILINE))
    body = re.sub(r'^\[.*?\]\s*', '', text, flags=re.MULTILINE)

    # Detect time trouble (<30s) from [%clk H:MM:SS] or [%clk M:SS] tags
    clocks = re.findall(r'\[%clk\s+(?:(\d+):)?(\d+):(\d+(?:\.\d+)?)\]', body)
    time_trouble_plies = 0
    for h, m, s in clocks:
        total_sec = int(h or 0) * 3600 + int(m) * 60 + float(s)
        if total_sec < 30.0:
            time_trouble_plies += 1

    clean_moves = re.sub(r'\{.*?\}', '', body, flags=re.DOTALL)
    move_numbers = re.findall(r'\b(\d+)\.', clean_moves)
    total_moves = int(move_numbers[-1]) if move_numbers else 0

    return {
        "white": headers.get("White", "Unknown"),
        "black": headers.get("Black", "Unknown"),
        "result": headers.get("Result", "*"),
        "eco": headers.get("ECO", "N/A"),
        "opening": headers.get("Opening", headers.get("ECOUrl", "Unknown Opening")),
        "total_moves": total_moves,
        "time_trouble_plies": time_trouble_plies,
        "clock_samples": len(clocks),
    }


@functions_framework.cloud_event
def process_pgn(cloud_event):
    data = cloud_event.data
    bucket_name = data["bucket"]
    file_name = data["name"]

    if not file_name.lower().endswith(".pgn"):
        return

    blob = storage_client.bucket(bucket_name).blob(file_name)
    pgn_content = blob.download_as_bytes().decode("utf-8", errors="replace")
    parsed = parse_pgn(pgn_content)

    salt = get_secret_salt()
    digest = hashlib.sha256(f"{salt}:{file_name}".encode()).hexdigest()[:12]

    doc_id = file_name.replace("/", "_")
    db.collection("analyzed_games").document(doc_id).set({
        "file_name": file_name,
        "audit_hash": digest,
        "status": "ANALYZED",
        "analyzed_at": datetime.now(timezone.utc).isoformat(),
        **parsed
    })
