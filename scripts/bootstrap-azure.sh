#!/usr/bin/env bash
# ===========================================================================
# One-time bootstrap for the CI/CD pipeline. Creates:
#   1. A storage account/container for Terraform remote state
#   2. An Azure AD application + service principal for GitHub Actions
#   3. Federated credentials (OIDC) so GitHub authenticates WITHOUT a secret
#   4. Role assignments (Contributor on the subscription; Blob Data Contributor
#      on the state account for the keyless backend)
#
# Run once, logged in as a user with rights to create app registrations and
# assign roles (Owner + Application Administrator, or equivalent):
#   az login
#   ./scripts/bootstrap-azure.sh
#
# If the GitHub CLI (gh) is installed and authenticated, this also sets the
# repository variables and creates the "production" environment automatically.
# Otherwise it prints the values for you to add under
# Settings > Secrets and variables > Actions. OIDC needs no secret.
# ===========================================================================
set -euo pipefail

# --- EDIT THESE -------------------------------------------------------------
GITHUB_ORG="hugofe"                              # GitHub org/user that owns the repo
GITHUB_REPO="baliohq-azure-terraform-ad-lab"     # repository name
ENVIRONMENT="production"              # GitHub Environment that gates apply
LOCATION="eastus"
APP_NAME="gha-windows-ad-lab"
STATE_RG="tfstate-rg"
STATE_SA="tfstate$RANDOM$RANDOM"      # must be globally unique, <=24 chars
STATE_CONTAINER="tfstate"
# ---------------------------------------------------------------------------

SUBSCRIPTION_ID=$(az account show --query id -o tsv)
TENANT_ID=$(az account show --query tenantId -o tsv)
ISSUER="https://token.actions.githubusercontent.com"
AUDIENCE="api://AzureADTokenExchange"

echo "==> Creating remote state storage"
az group create -n "$STATE_RG" -l "$LOCATION" -o none
az storage account create -n "$STATE_SA" -g "$STATE_RG" -l "$LOCATION" \
  --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
  --allow-blob-public-access false -o none
STATE_SA_ID=$(az storage account show -n "$STATE_SA" -g "$STATE_RG" --query id -o tsv)
STATE_KEY=$(az storage account keys list -n "$STATE_SA" -g "$STATE_RG" --query '[0].value' -o tsv)
az storage container create -n "$STATE_CONTAINER" --account-name "$STATE_SA" \
  --account-key "$STATE_KEY" -o none

echo "==> Creating Azure AD app + service principal"
APP_ID=$(az ad app create --display-name "$APP_NAME" --query appId -o tsv)
az ad sp create --id "$APP_ID" -o none

echo "==> Adding federated credentials (OIDC, no secret)"
# Pull requests -> plan
az ad app federated-credential create --id "$APP_ID" --parameters "{
  \"name\":\"github-pull-request\",
  \"issuer\":\"$ISSUER\",
  \"subject\":\"repo:$GITHUB_ORG/$GITHUB_REPO:pull_request\",
  \"audiences\":[\"$AUDIENCE\"]
}" -o none
# Protected environment -> apply
az ad app federated-credential create --id "$APP_ID" --parameters "{
  \"name\":\"github-environment\",
  \"issuer\":\"$ISSUER\",
  \"subject\":\"repo:$GITHUB_ORG/$GITHUB_REPO:environment:$ENVIRONMENT\",
  \"audiences\":[\"$AUDIENCE\"]
}" -o none
# Pushes to main -> verify job (runs after apply, no environment gate)
az ad app federated-credential create --id "$APP_ID" --parameters "{
  \"name\":\"github-main-branch\",
  \"issuer\":\"$ISSUER\",
  \"subject\":\"repo:$GITHUB_ORG/$GITHUB_REPO:ref:refs/heads/main\",
  \"audiences\":[\"$AUDIENCE\"]
}" -o none

echo "==> Assigning roles"
# Lab resources. Scope to a single RG with a custom role for least privilege in
# production; Contributor on the subscription keeps this lab simple.
az role assignment create --assignee "$APP_ID" --role "Contributor" \
  --scope "/subscriptions/$SUBSCRIPTION_ID" -o none
# Keyless state backend.
az role assignment create --assignee "$APP_ID" --role "Storage Blob Data Contributor" \
  --scope "$STATE_SA_ID" -o none

echo "==> Configuring the GitHub repository"
REPO="$GITHUB_ORG/$GITHUB_REPO"
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  set +e
  gh variable set AZURE_CLIENT_ID       --repo "$REPO" --body "$APP_ID"
  gh variable set AZURE_TENANT_ID       --repo "$REPO" --body "$TENANT_ID"
  gh variable set AZURE_SUBSCRIPTION_ID --repo "$REPO" --body "$SUBSCRIPTION_ID"
  gh variable set TFSTATE_RG            --repo "$REPO" --body "$STATE_RG"
  gh variable set TFSTATE_SA            --repo "$REPO" --body "$STATE_SA"
  gh variable set TFSTATE_CONTAINER     --repo "$REPO" --body "$STATE_CONTAINER"

  # Create the environment, then try to add the current user as required reviewer.
  gh api --method PUT "repos/$REPO/environments/$ENVIRONMENT" >/dev/null 2>&1
  USER_ID=$(gh api user --jq .id 2>/dev/null)
  if [ -n "${USER_ID:-}" ]; then
    printf '{"reviewers":[{"type":"User","id":%s}]}' "$USER_ID" \
      | gh api --method PUT "repos/$REPO/environments/$ENVIRONMENT" --input - >/dev/null 2>&1 \
      && echo "    Environment '$ENVIRONMENT' created with you as required reviewer." \
      || echo "    Environment '$ENVIRONMENT' created; could not set a reviewer (needs GitHub Pro for private repos, or a public repo) - set it in Settings > Environments."
  fi
  set -e
  echo "    Repository variables set."
else
  echo "    gh not found / not authenticated - set the variables below by hand."
fi

cat <<EOF

============================================================================
Bootstrap complete.

GitHub repository VARIABLES (set automatically if gh was available, otherwise
add them under Settings > Secrets and variables > Actions > Variables):

  AZURE_CLIENT_ID        = $APP_ID
  AZURE_TENANT_ID        = $TENANT_ID
  AZURE_SUBSCRIPTION_ID  = $SUBSCRIPTION_ID
  TFSTATE_RG             = $STATE_RG
  TFSTATE_SA             = $STATE_SA
  TFSTATE_CONTAINER      = $STATE_CONTAINER

Still to do by hand:
  - Set ALLOWED_RDP_CIDR to your public IP (left out so it stays yours):
      gh variable set ALLOWED_RDP_CIDR --repo "$REPO" --body "\$(curl -s https://api.ipify.org)/32"
  - Confirm the "$ENVIRONMENT" environment has you as a required reviewer
    (needs GitHub Pro for private repos, or a public repo).
  - Optional: add the INFRACOST_API_KEY secret (free key) for cost estimates.
  - For local runs: cp terraform/backend.hcl.example terraform/backend.hcl
    and fill in the TFSTATE_* values above.
============================================================================
EOF
