terraform {
  required_version = ">= 1.5"
  backend "gcs" {
    bucket = "tfstate-pgn-analyzer-83314"
    prefix = "gcp"
  }
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
  }
}

variable "project_id" {
  default = "pgn-analyzer-83314"
}

variable "region" {
  default = "europe-west1"
}

provider "google" {
  project = var.project_id
  region  = var.region
}

# Private bucket for uploaded .pgn files
resource "google_storage_bucket" "pgn_uploads" {
  name                        = "pgn-uploads-${var.project_id}"
  location                    = var.region
  uniform_bucket_level_access = true
  force_destroy               = true
}

# Firestore Native database
resource "google_firestore_database" "default" {
  name        = "(default)"
  location_id = var.region
  type        = "FIRESTORE_NATIVE"
}

# Secret Manager for audit salt
resource "google_secret_manager_secret" "analyzer_salt" {
  secret_id = "analyzer-salt"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "analyzer_salt_v1" {
  secret      = google_secret_manager_secret.analyzer_salt.id
  secret_data = "multicloud-pgn-salt-2026"
}

# Function source archive
data "archive_file" "function_zip" {
  type        = "zip"
  source_dir  = "${path.module}/../../function"
  output_path = "/tmp/pgn-function.zip"
}

resource "google_storage_bucket" "function_source_bucket" {
  name                        = "fn-src-${var.project_id}"
  location                    = var.region
  uniform_bucket_level_access = true
  force_destroy               = true
}

resource "google_storage_bucket_object" "function_zip_obj" {
  name   = "function-${data.archive_file.function_zip.output_md5}.zip"
  bucket = google_storage_bucket.function_source_bucket.name
  source = data.archive_file.function_zip.output_path
}

# Service account for Cloud Function
resource "google_service_account" "function_sa" {
  account_id   = "pgn-function-sa"
  display_name = "PGN Analyzer Cloud Function SA"
}

resource "google_project_iam_member" "function_firestore" {
  project = var.project_id
  role    = "roles/datastore.user"
  member  = "serviceAccount:${google_service_account.function_sa.email}"
}

resource "google_project_iam_member" "function_storage" {
  project = var.project_id
  role    = "roles/storage.objectViewer"
  member  = "serviceAccount:${google_service_account.function_sa.email}"
}

resource "google_secret_manager_secret_iam_member" "function_secret" {
  secret_id = google_secret_manager_secret.analyzer_salt.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.function_sa.email}"
}

# Event-driven Cloud Function (2nd Gen) triggered by GCS object finalize
resource "google_cloudfunctions2_function" "pgn_processor" {
  name     = "process-pgn"
  location = var.region

  build_config {
    runtime     = "python311"
    entry_point = "process_pgn"
    source {
      storage_source {
        bucket = google_storage_bucket.function_source_bucket.name
        object = google_storage_bucket_object.function_zip_obj.name
      }
    }
  }

  service_config {
    max_instance_count    = 2
    available_memory      = "256M"
    timeout_seconds       = 60
    service_account_email = google_service_account.function_sa.email
    environment_variables = {
      ANALYZER_SALT_SECRET_ID = google_secret_manager_secret_version.analyzer_salt_v1.name
    }
  }

  event_trigger {
    trigger_region = var.region
    event_type     = "google.cloud.storage.object.v1.finalized"
    retry_policy   = "RETRY_POLICY_DO_NOT_RETRY"
    event_filters {
      attribute = "bucket"
      value     = google_storage_bucket.pgn_uploads.name
    }
  }
}

# Service Account for Azure Backend (stored in Azure Key Vault)
resource "google_service_account" "azure_backend_sa" {
  account_id   = "azure-backend-sa"
  display_name = "Azure Backend Cross-Cloud SA"
}

resource "google_project_iam_member" "azure_backend_storage" {
  project = var.project_id
  role    = "roles/storage.objectAdmin"
  member  = "serviceAccount:${google_service_account.azure_backend_sa.email}"
}

resource "google_project_iam_member" "azure_backend_firestore" {
  project = var.project_id
  role    = "roles/datastore.user"
  member  = "serviceAccount:${google_service_account.azure_backend_sa.email}"
}

resource "google_service_account_key" "azure_backend_key" {
  service_account_id = google_service_account.azure_backend_sa.name
}

output "gcp_bucket_name" {
  value = google_storage_bucket.pgn_uploads.name
}

output "azure_backend_sa_key" {
  value     = base64decode(google_service_account_key.azure_backend_key.private_key)
  sensitive = true
}
