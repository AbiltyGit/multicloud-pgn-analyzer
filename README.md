# Multi-Cloud Chess PGN Analyzer

A multi-cloud web application built on **Microsoft Azure** and **Google Cloud Platform (GCP)** that analyzes chess `.pgn` files for metadata (White, Black, Result, ECO, Opening) and detects time-trouble plies (`[%clk ...]` under 30 seconds).

## Architecture

```mermaid
flowchart LR
    User[Browser / User] -->|Entra ID Login| Entra[Microsoft Entra ID]
    User -->|Static Web App| SWA[Azure Static Web Apps + GA4]
    SWA -->|JWT Bearer Token| ACA[Azure Container Apps - FastAPI]
    ACA -->|Managed Identity| AKV[Azure Key Vault]
    ACA -->|Upload .pgn| GCS[GCP Cloud Storage]
    GCS -->|Object Finalize Event| GCF[GCP Cloud Functions 2nd Gen]
    GCF -->|Read Salt| GSM[GCP Secret Manager]
    GCF -->|Write Analysis| FS[GCP Firestore]
    ACA -->|Read Games| FS
```

### Component Placement & Justification

| Component | Cloud | Service | Why |
| :--- | :--- | :--- | :--- |
| **Authentication** | Azure | Microsoft Entra ID | Mandatory requirement; integrates with MSAL.js and FastAPI JWKS validation. |
| **Frontend** | Azure | Azure Static Web Apps (Free) | Zero-cost static hosting for `index.html` + MSAL.js + GA4 (`upload_pgn` custom event). |
| **Backend API** | Azure | Azure Container Apps | Serverless containers that scale to zero; validates Entra JWTs and bridges Azure to GCP. |
| **Secrets (Azure)** | Azure | Azure Key Vault | Stores the GCP Service Account key; accessed by Container Apps via Managed Identity. |
| **Object Storage** | GCP | Cloud Storage (Private Bucket) | Stores uploaded `.pgn` files privately and emits finalize events. |
| **Event Function** | GCP | Cloud Functions (2nd Gen) | Triggered by `google.cloud.storage.object.v1.finalized`; parses `.pgn` and writes to Firestore. |
| **Database** | GCP | Cloud Firestore (Native) | Serverless NoSQL database with generous free tier. |
| **Secrets (GCP)** | GCP | Secret Manager | Stores `analyzer-salt` used by the Cloud Function for audit hashing. |

## Resources Created by Hand (and Justified)

1. **Terraform Remote State Storage** (`rg-tfstate-pgn` / `tfstatepgn312579209` on Azure, `gs://tfstate-pgn-analyzer-83314` on GCP): Must exist before `terraform init` can configure remote state.
2. **OIDC Federated Credentials & Entra ID App Registration**: Required to authenticate GitHub Actions without long-lived secrets.
3. **Budget Alerts ($5 USD)**: Created on both Azure and GCP accounts before provisioning resources.

## Cost Estimate & Budget Alerts

All services use free tiers or scale-to-zero serverless pricing (estimated cost: **< $1 USD** for the project lifecycle).

### Azure Budget Alert
![Azure Budget Alert](AzureAlarmCensored.png)

### GCP Budget Alert
![GCP Budget Alert](GCPAlarm.png)

### Actual Cost Screenshots
![Azure Actual Cost](AzureCost.png)
![GCP Actual Cost](GCPCost.png)

## How to Deploy

1. Push to `main` or open a Pull Request to trigger `.github/workflows/deploy.yml` (runs `terraform plan` on PR, `terraform apply` + Docker build on `main`).
2. After demoing, run `terraform destroy` in `infra/azure` and `infra/gcp` to tear down all resources.

## Member Contributions

- **Solo Project (AbiltyGit):** Designed and implemented the multi-cloud architecture, Terraform IaC stacks (`infra/azure`, `infra/gcp`), FastAPI backend, event-driven Cloud Function, MSAL + GA4 frontend, and GitHub Actions OIDC CI/CD pipeline.

## Demo Video

- Link: *(Add YouTube Unlisted / Drive link here after recording)*
