import os
import json
import uuid
import jwt
from jwt import PyJWKClient
from fastapi import FastAPI, UploadFile, File, Depends, HTTPException, Header
from fastapi.middleware.cors import CORSMiddleware
from azure.identity import DefaultAzureCredential
from azure.keyvault.secrets import SecretClient
from google.oauth2 import service_account
from google.cloud import storage, firestore

app = FastAPI(title="Multi-Cloud PGN Analyzer API")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

TENANT_ID = os.environ["AZURE_TENANT_ID"]
CLIENT_ID = os.environ["ENTRA_CLIENT_ID"]
KEY_VAULT_URL = os.environ["AZURE_KEY_VAULT_URL"]
GCP_BUCKET_NAME = os.environ["GCP_BUCKET_NAME"]
GCP_PROJECT_ID = os.environ["GCP_PROJECT_ID"]

JWKS_URL = f"https://login.microsoftonline.com/{TENANT_ID}/discovery/v2.0/keys"
jwks_client = PyJWKClient(JWKS_URL)


def get_gcp_clients():
    # Fetch GCP Service Account JSON from Azure Key Vault (Zero plain-text secret)
    az_cred = DefaultAzureCredential()
    kv_client = SecretClient(vault_url=KEY_VAULT_URL, credential=az_cred)
    gcp_sa_json = kv_client.get_secret("gcp-sa-key").value
    gcp_creds = service_account.Credentials.from_service_account_info(json.loads(gcp_sa_json))
    return (
        storage.Client(project=GCP_PROJECT_ID, credentials=gcp_creds),
        firestore.Client(project=GCP_PROJECT_ID, credentials=gcp_creds),
    )


def verify_entra_token(authorization: str = Header(...)) -> dict:
    if not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Invalid Authorization header")
    token = authorization.split(" ", 1)[1]
    try:
        signing_key = jwks_client.get_signing_key_from_jwt(token)
        payload = jwt.decode(
            token,
            signing_key.key,
            algorithms=["RS256"],
            audience=CLIENT_ID,
            options={"verify_iss": False},
        )
        return payload
    except Exception as exc:
        raise HTTPException(status_code=401, detail=f"Token validation failed: {exc}")


@app.get("/health")
def health():
    return {"status": "ok"}


@app.post("/api/upload")
async def upload_pgn(file: UploadFile = File(...), user: dict = Depends(verify_entra_token)):
    if not file.filename.lower().endswith(".pgn"):
        raise HTTPException(status_code=400, detail="Only .pgn files are accepted")
    gcs, _ = get_gcp_clients()
    blob_name = f"{uuid.uuid4().hex[:8]}_{file.filename}"
    content = await file.read()
    gcs.bucket(GCP_BUCKET_NAME).blob(blob_name).upload_from_string(content, content_type="text/plain")
    return {"uploaded": blob_name, "user": user.get("preferred_username", "authenticated")}


@app.get("/api/games")
def list_games(user: dict = Depends(verify_entra_token)):
    _, db = get_gcp_clients()
    docs = db.collection("analyzed_games").order_by("analyzed_at", direction=firestore.Query.DESCENDING).limit(20).stream()
    return {"games": [d.to_dict() for d in docs]}
