# Changelog

All notable changes to this project are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed
- Apply the Microsoft Cloud Adoption Framework resource-naming convention
  (`<type-abbreviation>-<workload>`, e.g. `rg-`, `vnet-`, `snet-`, `nsg-`,
  `pip-`, `nic-`, `vm-`, `st`) across all services, via a `names` local
- Default region to `westus2` and `vm_size` to `Standard_D2s_v3`. On a default
  subscription the burstable B-series has 0 quota (`Bsv2`) or capacity
  restrictions (`B2s`, in both eastus and westus2); `D2s_v3` has quota and
  capacity in westus2

### Fixed
- Sanitize the storage account name to drop the Azure-reserved word `windows`
  (derived from `project_name`), which `apply` rejected as a reserved/trademarked
  word
- Locate the built-in Administrator by its well-known RID (-500) rather than by
  the name "Administrator" in the Stage 1 bootstrap, which failed with
  "User Administrator was not found" on the marketplace image and aborted the
  Custom Script Extension

## [0.1.0] - 2026-06-20

### Added
- Terraform configuration for Azure provisioning a Windows Server 2022 lab:
  - Resource group, virtual network and subnet
  - Network Security Group allowing RDP (3389) from a trusted CIDR only
  - Standard public IP and network interface
  - Windows Server 2022 virtual machine (`azurerm_windows_virtual_machine`)
  - Storage account + private blob container (with TLS 1.2, HTTPS-only,
    no public blobs, blob versioning)
- Two-stage PowerShell automation delivered via the Custom Script Extension:
  - Stage 1: fixes the built-in Administrator password, installs AD DS,
    promotes to the first Domain Controller of a new forest, points DNS to the
    local server, and reboots
  - Stage 2: creates a test OU and user, a GPO that auto-launches Notepad at
    logon, a GPO that restricts C:\ for non-admins, and a daily reboot task
- Generated credentials via `random_password` (admin, DSRM, test user)
- Remote state in Azure Blob Storage (`azurerm` backend, keyless via OIDC)
- One-time bootstrap script (`scripts/bootstrap-azure.sh`) for remote state, the
  Azure AD app, GitHub OIDC federated credentials and role assignments
- GitHub Actions CI/CD pipeline (`.github/workflows/terraform.yml`):
  `fmt` / `validate` / TFLint / Trivy on every run, `plan` posted as a PR comment
  with an Infracost estimate, `apply` on merge to `main` gated by a protected
  environment, and a `verify` job that polls the VM with `az vm run-command`
  until the DC is fully configured — authenticating to Azure with OIDC (no
  stored secret)
- Idempotent Stage 1: re-runs (triggered by a script-hash change) skip promotion
  and re-apply Stage 2, so GPO/config changes flow through the pipeline without
  recreating the VM
- `scripts/verify-ad.ps1` post-configuration checks (CI + manual)
- `.pre-commit-config.yaml` running `fmt` / TFLint / Trivy locally
- README with architecture, deployment, automation, RDP and verification steps

[Unreleased]: https://example.com/compare/v0.1.0...HEAD
[0.1.0]: https://example.com/releases/tag/v0.1.0
