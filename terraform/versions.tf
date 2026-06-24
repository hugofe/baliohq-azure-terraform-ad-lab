terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.11"
    }
  }

  # ---------------------------------------------------------------------------
  # Remote state in Azure Blob Storage. Config is supplied at init time via
  # -backend-config (CI passes repo variables; locally use backend.hcl):
  #   terraform init -backend-config=backend.hcl
  # The state account/container are created once by scripts/bootstrap-azure.sh.
  # use_azuread_auth=true means the backend authenticates with the same OIDC
  # identity (no storage account key needed).
  # ---------------------------------------------------------------------------
  backend "azurerm" {}
}
