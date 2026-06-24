provider "azurerm" {
  features {
    resource_group {
      # Let `terraform destroy` remove the RG even if it still holds resources.
      prevent_deletion_if_contains_resources = false
    }
  }

  # azurerm 4.x requires a subscription id. Either set this variable, or export
  # ARM_SUBSCRIPTION_ID (e.g. export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)).
  # When var.subscription_id is null this argument is ignored and the env var / CLI is used.
  subscription_id = var.subscription_id
}
