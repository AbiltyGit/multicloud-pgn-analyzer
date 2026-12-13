terraform {
  required_version = ">= 1.5"
  backend "azurerm" {
    resource_group_name  = "rg-tfstate-pgn"
    storage_account_name = "tfstatepgn312579209"
    container_name       = "tfstate"
    key                  = "azure.tfstate"
    use_oidc             = true
  }
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {}
  use_oidc = true
}

data "azurerm_client_config" "current" {}

variable "location" {
  default = "northeurope"
}

variable "entra_client_id" {
  default = "cf13cf5d-f7ea-4fa4-ac1f-ce352adb27c0"
}

variable "gcp_project_id" {
  default = "pgn-analyzer-83314"
}

variable "gcp_bucket_name" {
  default = "pgn-uploads-pgn-analyzer-83314"
}

variable "gcp_sa_key_json" {
  type      = string
  sensitive = true
  default   = "{}"
}

resource "azurerm_resource_group" "main" {
  name     = "rg-pgn-analyzer"
  location = var.location
}

resource "azurerm_key_vault" "kv" {
  name                       = "kv-pgn-analyzer-83314"
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  purge_protection_enabled   = false
}

resource "azurerm_role_assignment" "tf_kv_admin" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_key_vault_secret" "gcp_sa_key" {
  name         = "gcp-sa-key"
  value        = var.gcp_sa_key_json
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [azurerm_role_assignment.tf_kv_admin]
}

resource "azurerm_container_app_environment" "env" {
  name                = "cae-pgn-analyzer"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
}

resource "azurerm_container_app" "backend" {
  name                         = "ca-pgn-backend"
  container_app_environment_id = azurerm_container_app_environment.env.id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"

  identity {
    type = "SystemAssigned"
  }

  ingress {
    external_enabled = true
    target_port      = 8000
    traffic_weight {
      percentage      = 100
      latest_revision = true
    }
  }

  template {
    min_replicas = 0
    max_replicas = 1

    container {
      name   = "backend"
      image  = "ghcr.io/abiltygit/multicloud-pgn-analyzer-backend:latest"
      cpu    = 0.25
      memory = "0.5Gi"

      env {
        name  = "AZURE_TENANT_ID"
        value = data.azurerm_client_config.current.tenant_id
      }
      env {
        name  = "ENTRA_CLIENT_ID"
        value = var.entra_client_id
      }
      env {
        name  = "AZURE_KEY_VAULT_URL"
        value = azurerm_key_vault.kv.vault_uri
      }
      env {
        name  = "GCP_BUCKET_NAME"
        value = var.gcp_bucket_name
      }
      env {
        name  = "GCP_PROJECT_ID"
        value = var.gcp_project_id
      }
    }
  }
}

resource "azurerm_role_assignment" "backend_kv_reader" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_container_app.backend.identity[0].principal_id
}

resource "azurerm_static_web_app" "frontend" {
  name                = "swa-pgn-analyzer"
  resource_group_name = azurerm_resource_group.main.name
  location            = "westeurope"
  sku_tier            = "Free"
  sku_size            = "Free"
}

output "backend_url" {
  value = "https://${azurerm_container_app.backend.ingress[0].fqdn}"
}

output "frontend_url" {
  value = "https://${azurerm_static_web_app.frontend.default_host_name}"
}
