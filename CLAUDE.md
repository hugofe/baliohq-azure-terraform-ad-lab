# CLAUDE.md

Project memory and working agreement for this repository. Follow these
conventions in every change.

## Project overview

Infrastructure-as-Code that provisions a **Windows Server 2022** VM on **Azure**,
promotes it to a **Domain Controller**, and configures GPOs, a test OU/user and a
daily reboot task — fully automated via Terraform + a two-stage PowerShell
bootstrap.

This is a **technical assessment deliverable**. Optimize for a clean, readable
git history and for the configuration being obviously correct to a reviewer.
Solo developer: keep the process lightweight but disciplined.

## Tech stack

- Terraform `>= 1.6`
- Providers: `hashicorp/azurerm ~> 4.0`, `hashicorp/random ~> 3.6`, `hashicorp/time ~> 0.11`
- PowerShell (Stage 1 + Stage 2 server config)
- GitHub Actions CI/CD: validate + plan (PR) / apply (merge), OIDC auth, remote state
- `pre-commit` for local checks (mirrors CI)

## Repository layout

```
terraform/
  versions.tf          # terraform + provider pins, remote backend
  providers.tf         # azurerm features{}, subscription_id
  variables.tf         # inputs + RDP validation
  main.tf              # all resources
  outputs.tf           # IP, RDP, sensitive passwords
  terraform.tfvars.example
  backend.hcl.example  # remote state config (copy to backend.hcl)
  scripts/
    bootstrap.ps1.tftpl  # Stage 1 (templated, run by Custom Script Extension)
    configure-ad.ps1     # Stage 2 (post-promotion, runs at startup)
scripts/
  bootstrap-azure.sh   # one-time: remote state + OIDC app + roles
  verify-ad.ps1        # post-config checks, used by the verify job + manually
.github/workflows/terraform.yml
.pre-commit-config.yaml
CHANGELOG.md
```

## Commands

Run from `terraform/`. Remote state is configured at init time:

- `terraform init -backend-config=backend.hcl` — init with remote state
- `terraform fmt -recursive` — format
- `terraform validate` — validate (use `-backend=false` if skipping init)
- `terraform plan -out=tfplan` — plan
- `terraform apply tfplan` — apply
- `terraform output -raw admin_password` / `terraform output rdp_endpoint`

Local quality gate (mirrors CI), set up once with `pre-commit install`:

- `pre-commit run --all-files` — fmt + tflint + trivy + hygiene hooks

**Always run `terraform fmt` and `terraform validate` before committing**
(pre-commit enforces this automatically).

Deployment is normally done by the pipeline, not locally: open a PR (plan is
posted as a comment), merge to `main`, approve the `apply` in the `production`
environment; the `verify` job then polls the VM until the DC is fully
configured. Editing `configure-ad.ps1` and merging re-applies config to the live
DC (idempotent re-run) without recreating the VM.

## Git workflow

Trunk-based with short-lived feature branches. `main` is always green.

- Branch off `main`: `feat/...`, `fix/...`, `docs/...`, `ci/...`, `chore/...`, `refactor/...`
- Open a **PR** for every change (this is what triggers CI), merge it yourself,
  then delete the branch. Do not commit straight to `main`.
- Keep branches small and focused on one logical change.

## Commit conventions

**Conventional Commits**, atomic, imperative mood.

Format: `type(scope): subject`
Types: `feat`, `fix`, `docs`, `ci`, `chore`, `refactor`, `test`, `build`, `perf`

Rules:
- Subject in the imperative, lowercase, no trailing period, ~50 chars
  ("add NSG rule", not "added" / "adding").
- One logical change per commit; every commit leaves the repo in a working state.
- Body (optional) explains **why**, not what — the diff already shows what.
- Never bundle unrelated changes into one commit.

Reference shape of a clean history for this project:

```
chore: scaffold terraform project (versions, providers, gitignore)
feat: add resource group and virtual network
feat: restrict RDP to a trusted CIDR via NSG
feat: add public IP, NIC and Windows Server 2022 VM
feat: deliver bootstrap script via storage blob and SAS
feat: automate AD DS promotion with custom script extension
feat: configure GPOs, test OU/user and daily reboot task
feat: add remote state backend and OIDC bootstrap script
ci: add plan-on-PR / apply-on-merge pipeline with OIDC
chore: add pre-commit hooks
docs: add README, CHANGELOG and CLAUDE.md
```

## Releases

Tag releases to match `CHANGELOG.md` (Keep a Changelog + SemVer):

```bash
git tag -a v0.1.0 -m "Initial Azure AD lab"
git push origin v0.1.0
```

Update `CHANGELOG.md` under `[Unreleased]` as part of the same PR that makes the
change.

## Guardrails — never commit

- `terraform.tfvars` (contains a real public IP) — only the `.example` is tracked
- `backend.hcl` (state account details) — only the `.example` is tracked
- `*.tfstate` / `*.tfstate.*` (contains generated passwords and the storage key)
- `.terraform/`, `tfplan`, `*.tfplan`
- `*.pem`, `*.key`

**Do** commit `.terraform.lock.hcl` (reproducible provider selection). Run
`git status` before the first commit to confirm `.gitignore` is catching the above.

## CI/CD conventions

- Auth to Azure is **OIDC only** (Workload Identity Federation). Never add a
  client secret or `ARM_CLIENT_SECRET` — if a step needs Azure access, it uses
  `azure/login@v2` with the federated identity.
- `plan` runs on PRs; `apply` runs on merge to `main` and is gated by the
  `production` GitHub Environment (required reviewer). Don't add an apply path
  that bypasses the environment approval.
- `verify` runs after `apply` (no environment gate — it uses the main-branch
  federated credential, so no second approval) and polls the VM with
  `az vm run-command` until `scripts/verify-ad.ps1` reports `VERIFY_RESULT=PASS`.
  If you add new server config, add a matching check there.
- Identifiers (`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`,
  `TFSTATE_*`, `ALLOWED_RDP_CIDR`) are repo **variables**, not secrets. The only
  secret is `INFRACOST_API_KEY`.

## Terraform conventions

- No hardcoded secrets. Passwords come from `random_password` and are exposed
  only as `sensitive` outputs.
- Tags applied per resource from the `local.tags` map (azurerm has no
  provider-level default tags). Remember some resources don't support `tags`
  (subnet, NSG rule, subnet/NSG association, storage container, storage blob) —
  don't add `tags` to those.
- Keep provider versions pinned with `~>`.
- `azurerm` 4.x requires a subscription id — set `ARM_SUBSCRIPTION_ID` or the
  `subscription_id` variable.

## Project invariants — do NOT break when refactoring

These are deliberate and load-bearing. If a change touches them, preserve the
behavior and explain why in the PR.

1. **Built-in Administrator pivot.** Azure forbids an `Administrator`/`admin` VM
   username, and the Azure-created local admin does not survive DC promotion.
   Stage 1 sets + enables the built-in `Administrator` password *before*
   promoting so login works afterward as `CORP\Administrator`. Do not "simplify"
   this away.
2. **Two-stage automation.** Promotion needs a reboot. Stage 1 uses
   `Install-ADDSForest -NoRebootOnCompletion`, registers an AtStartup task for
   Stage 2, then reboots. Stage 2 is idempotent and self-removes its task.
3. **Controlled, idempotent extension re-run.** `time_static.sas` freezes the
   SAS so it does not churn on every apply. The extension re-runs *only* when the
   rendered script changes (`md5(local.bootstrap_script)` in `settings`). Stage 1
   is idempotent: if the box is already a DC (`ProductType -eq 2`) it skips the
   Administrator pivot and promotion and just re-runs Stage 2 (no reboot). Keep
   both the frozen SAS and the `isDC` guard — removing the guard would make a
   re-run call `Install-ADDSForest` on an existing DC and fail.
4. **DNS repoint happens in-OS.** NIC DNS stays on Azure default (so the
   extension can reach storage); Stage 1 sets DNS to `127.0.0.1` after AD
   DS/DNS installs. Don't move this to the NIC at create time.
5. **NSG never opens to the internet.** The RDP rule is scoped to
   `allowed_rdp_cidr`, and a variable `validation` rejects `0.0.0.0/0` / `*`.
   Keep that guard. (Azure Bastion — removing the public IP entirely — is a
   documented future enhancement in the README, not implemented.)
6. **`computer_name = "DC01"`.** Windows hostname must be <= 15 chars; the VM
   resource name is longer, so `computer_name` is set explicitly.

## Templating note

`bootstrap.ps1.tftpl` is rendered by `templatefile()`. Only these placeholders
are substituted: `domain_name`, `domain_netbios_name`, `dsrm_password`,
`test_user_password`, `admin_password`, `configure_script_b64`. All PowerShell
variables must use the brace-less `$var` form so `templatefile` leaves them
alone. Never introduce a stray `${...}` or `%{...}` in that file.
