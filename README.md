# Windows Server 2022 AD DS Lab on Azure (Terraform)

Infrastructure-as-Code that provisions a Windows Server 2022 VM on Azure,
promotes it to a Domain Controller, and configures Group Policy, a test
OU/user and a daily reboot task — fully automated, end to end.

---

## What it builds

| Requirement | Implemented with |
| --- | --- |
| Windows Server 2022 instance | `azurerm_windows_virtual_machine` (image `2022-datacenter-g2`) |
| Object storage bucket | `azurerm_storage_account` + private blob container |
| Security group allowing RDP | `azurerm_network_security_group` + rule for TCP 3389 from your IP only |
| Install AD DS + promote to DC | `Install-WindowsFeature` + `Install-ADDSForest` (Stage 1) |
| GPO: auto-launch Notepad at logon | `Auto-Launch Notepad` GPO (Stage 2) |
| Scheduled task: daily reboot | `Daily Reboot` task at 03:00 (Stage 2) |
| *(nice to have)* Test OU + user | `TestOU` + `testuser` (Stage 2) |
| *(nice to have)* GPO: restrict C:\ | `Restrict C Drive` GPO linked to TestOU (Stage 2) |
| *(nice to have)* Full automation | Custom Script Extension + two-stage PowerShell |

---

## Architecture

```
Resource Group (rg-windows-ad-lab)
│
├── Virtual Network 10.30.0.0/16
│   └── Subnet 10.30.1.0/24  ── associated ──► NSG (Allow-RDP 3389 from your IP)
│
├── Public IP (Standard, Static)
│        │
│   Network Interface
│        │
├── Windows Server 2022 VM  "DC01"  ──► Domain Controller for corp.example.com
│        ▲
│        │ Custom Script Extension downloads bootstrap.ps1 (SAS) and runs it
│        │
└── Storage Account (TLS1.2, HTTPS-only, no public blobs, versioned)
         └── container "scripts" → bootstrap.ps1
```

Automation flow:

```
terraform apply
   └─ VM boots → Custom Script Extension runs Stage 1 (bootstrap.ps1):
        1. set + enable built-in Administrator password
        2. write Stage 2 to disk + register AtStartup task
        3. Install-WindowsFeature AD-Domain-Services
        4. Install-ADDSForest -NoRebootOnCompletion
        5. set DNS to 127.0.0.1 → reboot in 120s
   └─ reboot completes promotion → AtStartup task runs Stage 2 (configure-ad.ps1):
        OU + user, Notepad GPO, Restrict-C GPO, Daily Reboot task → self-clean
```

---

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.6
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) (`az`)
- An Azure subscription with rights to create the resources above
- An RDP client
- *(optional)* [pre-commit](https://pre-commit.com) for local checks (`pre-commit install`)

---

## First run (one-time setup)

From a clean machine to a verified Domain Controller. Steps 2–3 are a one-time
bootstrap; after that you deploy by merging to `main`.

### 1. Tools & login

Install Terraform >= 1.6, Azure CLI (`az`), git, and an RDP client. Optional:
GitHub CLI (`gh`, lets the bootstrap configure the repo for you), pre-commit,
Infracost CLI.

```bash
az login
az account show --query id -o tsv   # confirm the right subscription
```

### 2. Create the GitHub repo (empty)

Create it first so the bootstrap can wire credentials to it. **Don't push yet** —
the pipeline needs the OIDC credentials and variables in place first, or the
first run fails.

```bash
gh repo create <org>/baliohq-azure-ad-lab --public
```

### 3. Bootstrap Azure + GitHub (one command)

Edit the variables at the top of `scripts/bootstrap-azure.sh` (`GITHUB_ORG`,
`GITHUB_REPO`, region…), then run it:

```bash
./scripts/bootstrap-azure.sh
```

It creates the remote-state storage, the Entra ID app + service principal, the
OIDC federated credentials, and the role assignments. If `gh` is installed and
authenticated it **also sets the GitHub repository variables and creates the
`production` environment**; otherwise it prints the values for you to add under
Settings > Secrets and variables > Actions.

Finish by hand (the script reminds you):

- Set `ALLOWED_RDP_CIDR` to your public IP — left out on purpose so it stays
  yours: `gh variable set ALLOWED_RDP_CIDR --body "$(curl -s https://api.ipify.org)/32"`
- Confirm the `production` environment has you as a **required reviewer**. Note:
  environment protection rules need GitHub Pro for private repos, or a public repo.
- Optional: add the `INFRACOST_API_KEY` secret (free key) for cost estimates.

### 4. Deploy via the pipeline

```bash
git add . && git commit -m "chore: initial commit"
git push -u origin main
```

In the **Actions** tab: `validate` runs, `apply` waits for your approval in the
`production` environment, then `verify` polls the VM until the DC is fully
configured. Green = ready. (For later changes: branch → PR → review the plan
comment → merge → approve.)

### 5. Connect (RDP)

```bash
cd terraform
terraform output rdp_endpoint            # <ip>:3389
terraform output rdp_username            # CORP\Administrator
terraform output -raw admin_password
```

Wait ~5–10 minutes after apply (promotion + reboot + Stage 2). Log in as
`CORP\Administrator` — see the note under [Connect over RDP](#connect-over-rdp).

> Prefer running it locally instead of via the pipeline? See [Deploy](#deploy) —
> same remote state, using `backend.hcl` and `terraform.tfvars`.

### Public repository notes

This repo is safe to keep **public**:

- **Nothing secret is stored.** Azure auth is OIDC; `AZURE_CLIENT_ID` /
  `AZURE_TENANT_ID` / `AZURE_SUBSCRIPTION_ID` are identifiers, not credentials,
  held as repo *variables*. Access needs a GitHub-minted OIDC token whose subject
  matches a federated credential you created for this repo — it can't be forged
  elsewhere. The storage key is used only locally by the bootstrap to create the
  container; it never goes to GitHub (`use_azuread_auth = true`).
- **Fork PRs get no credentials.** GitHub withholds OIDC tokens, secrets and
  variables from workflows triggered by forked PRs, so the `plan` job's Azure
  login only succeeds for branches pushed to this repo. Keep collaborators
  trusted and leave "Require approval for all outside collaborators" on
  (Settings > Actions).
- **The approval gate is free.** Environment protection rules (the required
  reviewer on `production`) are free for public repos — the manual gate before
  `apply` costs nothing.
- **`INFRACOST_API_KEY`** is the only real secret; secrets are never exposed to
  fork PRs, so Infracost just skips there (already non-blocking).

---

## Deploy

There are two paths: run it locally for a quick demo, or let the **CI/CD
pipeline** provision it on merge (see [Automation](#automation-cicd)). Both use
the same remote state, so they stay in sync.

### Locally

```bash
# 1. Authenticate
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)

# 2. Configure variables
cd terraform
cp terraform.tfvars.example terraform.tfvars
#    edit terraform.tfvars and set allowed_rdp_cidr to YOUR public IP:
#    curl -s https://api.ipify.org

# 3. Point Terraform at the remote state backend (values from the bootstrap)
cp backend.hcl.example backend.hcl   # then fill it in

# 4. Provision
terraform init -backend-config=backend.hcl
terraform plan -out=tfplan
terraform apply tfplan
```

`apply` returns when the VM and the extension are created. The DC promotion and
Stage 2 finish **a few minutes later** on the box (one reboot in between).

---

## Connect over RDP

```bash
cd terraform
terraform output rdp_endpoint            # host:3389
terraform output rdp_username            # CORP\Administrator
terraform output -raw admin_password     # the password
```

> **Important — which account to use.** Azure does not allow naming the VM admin
> `Administrator`, so the VM is created with a bootstrap local admin
> (`azureadmin`). That local account does **not** survive DC promotion — only the
> built-in **Administrator** becomes the domain admin. Stage 1 therefore sets a
> known password on the built-in Administrator *before* promoting. After the box
> finishes, log in as **`CORP\Administrator`** with `admin_password`
> (the same value also works as `azureadmin` before promotion).

Give it ~5-10 minutes after `apply` before the domain login works (promotion +
reboot + Stage 2).

---

## Verify each requirement (run on the server)

```powershell
# Domain Controller is up
Get-ADDomainController | Select-Object Name, Domain, Forest

# Test OU and user
Get-ADOrganizationalUnit -Filter "Name -eq 'TestOU'"
Get-ADUser testuser

# GPOs exist and are linked
Get-GPO -All | Select-Object DisplayName
(Get-GPInheritance -Target (Get-ADDomain).DistinguishedName).GpoLinks.DisplayName

# Daily reboot task
Get-ScheduledTask -TaskName "Daily Reboot"

# Notepad GPO backing value
Get-GPRegistryValue -Name "Auto-Launch Notepad" `
  -Key "HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer\Run"
```

The **Notepad GPO** is a computer-scoped policy, so Notepad launches at the next
interactive logon (including the admin). The **Restrict C:\ GPO** targets
non-admin users in `TestOU`; since standard users cannot log on interactively to
a Domain Controller, verify it through policy reporting rather than by logging in
as the test user:

```powershell
gpresult /SCOPE USER /R
Get-GPOReport -Name "Restrict C Drive" -ReportType Html -Path C:\ad-lab\restrict-c.html
```

(In a real deployment the test user would log on to a domain-joined **member**
server/workstation, not the DC.)

---

## Automation (CI/CD)

The whole lifecycle is automated with **GitHub Actions** (`.github/workflows/terraform.yml`):

| Trigger | What runs |
| --- | --- |
| Pull request | `fmt` → `validate` → `tflint` → Trivy scan → `plan` (posted as a PR comment) → Infracost cost estimate |
| Merge to `main` | `validate` → **manual approval** → `apply` → `verify` (polls the VM until the DC is fully configured) |

Design choices that matter:

- **Keyless auth (OIDC).** GitHub authenticates to Azure with **Workload
  Identity Federation** — a federated credential on an Azure AD app trusts
  GitHub's OIDC token. No client secret is ever stored; the `id-token: write`
  permission mints a short-lived token per run. The same identity authenticates
  the state backend (`use_azuread_auth=true`), so no storage key either.
- **Plan on PR, apply on merge.** Every change is reviewed as a plan in the PR
  before it can reach `main`. Apply runs only after merge.
- **Manual approval gate.** The `apply` job targets a GitHub **Environment**
  (`production`) with a required reviewer, so infrastructure changes need a human
  click even though the flow is automated.
- **Closed loop (verify).** Because the server config (DC promotion + GPOs) runs
  via the VM extension and a post-reboot task, `apply` going green does not by
  itself prove the box is configured. A `verify` job polls the VM with
  `az vm run-command`, running `scripts/verify-ad.ps1` until every check passes
  (DC up, OU/user, both GPOs, reboot task, Stage 2 marker) — so the pipeline is
  only green when the DC is genuinely ready.
- **Day-2 config changes without recreating the VM.** The extension re-runs when
  the script content changes (a hash in its public settings); the idempotent
  Stage 1 detects it is already a DC, skips promotion, and re-applies Stage 2.
  So editing a GPO in `configure-ad.ps1` and merging reconfigures the live DC
  through the pipeline — no VM rebuild.
- **Remote state.** State lives in Azure Blob Storage (created by the bootstrap),
  with locking, so local and CI runs never diverge.
- **Supporting tools in the pipeline.** TFLint (lint), Trivy (IaC security
  scan), Infracost (cost visibility on every PR). `pre-commit` runs the same
  `fmt`/`tflint`/`trivy` locally so problems are caught before pushing.

### One-time setup

See [First run](#first-run-one-time-setup) for the full walkthrough. In short:
`scripts/bootstrap-azure.sh` provisions the remote-state backend and the OIDC
identity, and (when `gh` is authenticated) sets the repository variables and
creates the `production` environment for you. `INFRACOST_API_KEY` is the only
repository **secret** (free key from infracost.io); the Infracost steps are
non-blocking if it is absent.

### Desirable future enhancements (not implemented)

These are intentional, documented next steps — deliberately left out of the
current deliverable to keep scope tight, not gaps. The two highlighted below
(**scheduled drift detection** and a **policy-as-code gate** that denies public
IPs / open RDP and enforces tags before `apply`) are the priorities, with
concrete sketches so they can be dropped in later.

#### Drift detection (scheduled)

A cron-triggered workflow runs `terraform plan -detailed-exitcode` against live
infrastructure and opens a GitHub issue when code and reality have diverged
(exit code `2` = changes pending). Because scheduled runs execute on the default
branch, this reuses the existing `refs/heads/main` federated credential — no new
setup beyond the file.

```yaml
# .github/workflows/drift.yml
name: drift-detection
on:
  schedule:
    - cron: "0 6 * * *"      # daily 06:00 UTC
  workflow_dispatch:
permissions:
  id-token: write
  contents: read
  issues: write
jobs:
  drift:
    runs-on: ubuntu-latest
    defaults:
      run:
        working-directory: terraform
    steps:
      - uses: actions/checkout@v4
      - uses: azure/login@v2
        with:
          client-id: ${{ vars.AZURE_CLIENT_ID }}
          tenant-id: ${{ vars.AZURE_TENANT_ID }}
          subscription-id: ${{ vars.AZURE_SUBSCRIPTION_ID }}
      - uses: hashicorp/setup-terraform@v3
        with:
          terraform_version: "1.9.8"
      - name: Init
        run: terraform init -input=false   # + the same -backend-config flags as terraform.yml
      - name: Plan (detect drift)
        id: plan
        run: |
          set +e
          terraform plan -detailed-exitcode -lock=false -input=false
          echo "exitcode=$?" >> "$GITHUB_OUTPUT"
      - name: Open an issue on drift
        if: steps.plan.outputs.exitcode == '2'
        uses: actions/github-script@v7
        with:
          script: |
            await github.rest.issues.create({
              owner: context.repo.owner,
              repo: context.repo.repo,
              title: "Infrastructure drift detected",
              body: "A scheduled `terraform plan` found drift between code and live infrastructure.",
            });
```

#### Policy as code (OPA/Conftest gate)

A policy gate runs on the **plan JSON** before `apply`, enforcing rules
independently of the Terraform code — defense in depth (the rules below still
hold even if someone weakens a variable `validation`). Write policies in Rego and
evaluate with [Conftest](https://www.conftest.dev/):

```rego
# policy/azure.rego
package main

# Every taggable resource must carry the standard tags.
required_tags := {"Project", "Environment", "Owner", "ManagedBy"}

taggable_types := {
  "azurerm_resource_group", "azurerm_virtual_network",
  "azurerm_network_security_group", "azurerm_public_ip",
  "azurerm_network_interface", "azurerm_windows_virtual_machine",
  "azurerm_storage_account",
}

deny[msg] {
  rc := input.resource_changes[_]
  taggable_types[rc.type]
  rc.change.actions[_] != "delete"
  provided := {k | rc.change.after.tags[k]}
  missing := required_tags - provided
  count(missing) > 0
  msg := sprintf("%s is missing required tags: %v", [rc.address, missing])
}

# Never allow RDP open to the whole internet.
deny[msg] {
  rc := input.resource_changes[_]
  rc.type == "azurerm_network_security_rule"
  r := rc.change.after
  r.access == "Allow"
  r.destination_port_range == "3389"
  r.source_address_prefix == "0.0.0.0/0"
  msg := sprintf("%s exposes RDP to 0.0.0.0/0", [rc.address])
}
```

Wire it in between `plan` and `apply`:

```yaml
- name: Policy gate (Conftest)
  run: |
    terraform show -json tfplan > plan.json
    conftest test plan.json --policy ../policy
```

> A stricter production variant would also `deny` any `azurerm_public_ip` (the DC
> should sit behind **Azure Bastion** or a VPN). This lab uses a public IP on
> purpose, so that rule would need a documented exception until Bastion is added
> — exactly the kind of guardrail-vs-exception trade-off worth discussing.

#### Other

- **Azure Bastion** to remove the DC's public IP and broker RDP over the Azure
  backbone (no internet-facing 3389) — the production posture for remote access.
  Adds a dedicated `AzureBastionSubnet`, a Bastion host, and an NSG rule sourced
  from the Bastion subnet instead of a public CIDR.
- **Atlantis** or **Terraform Cloud/Spacelift** if this grows into a team with
  many concurrent PRs.
- **Renovate/Dependabot** to keep provider and action versions current.

---

## Tooling & cost

Everything running in the pipeline today is free. The only tool that needs a
(free) signup is Infracost, and it is wired as non-blocking. Paid / freemium
products appear **only** in the roadmap.

### In use now

| Tool | Role | Cost |
| --- | --- | --- |
| Terraform CLI | IaC engine | Free (BSL license; OpenTofu is an Apache-2.0 drop-in if needed) |
| azurerm / random / time | Terraform providers | Free (open-source) |
| GitHub Actions | CI/CD runner | Free for public repos; 2,000 min/month free on private |
| TFLint | Terraform linter | Free (open-source) |
| Trivy | IaC security scan | Free (open-source) |
| pre-commit | Local git hooks | Free (open-source) |
| Infracost | Cost estimate on PRs | Free — needs a free API key; already non-blocking |

### Roadmap only (not implemented)

| Tool | Role | Cost |
| --- | --- | --- |
| Conftest / OPA | Policy-as-code gate | Free (open-source) |
| Renovate / Dependabot | Dependency updates | Free |
| Atlantis | PR-based TF automation (self-hosted) | Free (open-source) |
| Terraform Cloud | Managed Terraform | Free tier (limited), then paid |
| Spacelift | Managed IaC | Freemium (fundamentally commercial) |
| Ansible | Day-2 config management | Free (open-source) |
| Azure Machine Configuration | Desired-state config | Azure usage (billed by consumption) |
| Azure Bastion | RDP without a public IP | Azure usage (billed per hour) |

> The biggest real cost is not tooling but the **Azure resources** this lab
> provisions (VM, Standard public IP, storage) — billed while running, not
> free-tier. Spin it up, demo, then `terraform destroy` (see [Cleanup](#cleanup)).

---

## Design decisions & best practices

- **No hardcoded secrets.** Admin, DSRM and test-user passwords are generated by
  `random_password` and surfaced only as `sensitive` outputs.
- **Least network exposure.** The NSG opens only 3389, only to
  `allowed_rdp_cidr`. A variable `validation` rejects `0.0.0.0/0` / `*`.
- **Image pinned by SKU, version `latest`.** Reproducible family, automatic
  patch level. Pin `version` for full determinism if required.
- **Tags via a single `locals` map** applied per resource (azurerm has no
  provider-level default tags).
- **Storage hardening.** TLS 1.2 minimum, HTTPS-only, public blob access
  disabled, blob versioning on.
- **Script delivery through the storage account.** The rendered Stage 1 script
  is uploaded as a blob and pulled by the Custom Script Extension using a
  read-only container **SAS**, kept in `protected_settings` (encrypted). A
  `time_static` resource freezes the SAS window so the extension is not
  re-triggered on every apply.
- **Two-stage, idempotent automation.** Promotion needs a reboot; Stage 1 uses
  `-NoRebootOnCompletion` so the extension reports success, then schedules the
  reboot. Stage 2 runs once at startup and self-removes its task. Re-running is
  safe (existence checks throughout).
- **DNS handled in-OS.** NIC DNS stays on Azure default so the extension can
  reach storage; Stage 1 repoints DNS to `127.0.0.1` after AD DS/DNS is
  installed, so the DC resolves its own zone.

### Notes & trade-offs (production hardening)

- **SAS vs Managed Identity.** Using a container SAS pulls the storage account
  key into state. A cleaner production pattern: give the VM a system-assigned
  **managed identity**, grant it *Storage Blob Data Reader*, and have the
  extension authenticate with `managedIdentity` instead of a SAS — no key in
  state. SAS was chosen here because it is deterministic (no RBAC propagation
  delay) for a one-shot lab deploy.
- **Single DC, single region.** No redundancy. Production AD wants >= 2 DCs.
- **Public RDP / Azure Bastion.** Even scoped to one IP, the DC still has a
  public IP with 3389 reachable from that IP. The recommended hardening is
  **Azure Bastion**: a managed jump host that removes the public IP and brokers
  RDP over the Azure backbone (browser or native client), leaving no
  internet-facing port. It is left as a documented future enhancement here
  because it adds a per-hour cost and is overkill for a single-VM lab — see the
  roadmap.
- **Storage network access.** The account allows public network access (so the
  extension can download). Production would restrict to a VNet/private endpoint.
- **Secrets in state.** State holds generated passwords and the storage key —
  use a remote backend with encryption + access control (see `versions.tf`).
- **Day-0 vs day-2.** Terraform + the VM extension is a *bootstrap* mechanism,
  not a continuous configuration manager. Editing `configure-ad.ps1` and merging
  *does* re-apply GPOs/OU/user to the live DC (the extension re-runs on a script
  hash and Stage 1 is idempotent), but re-testing the *promotion* itself means
  recreating the VM (`terraform apply -replace=azurerm_windows_virtual_machine.dc`).
  For ongoing OS state management at scale, prefer Ansible (agentless over WinRM)
  or **Azure Machine Configuration** (desired-state with Azure Policy compliance).

---

## Versioning strategy

- **Semantic Versioning** (`MAJOR.MINOR.PATCH`) for releases, tracked in
  `CHANGELOG.md` (Keep a Changelog).
- **Conventional Commits** (`feat:`, `fix:`, `docs:`, `chore:`…) for clear
  history and automatable changelogs/version bumps.
- **Trunk-based** development: short-lived branches → PR → `main`. CI
  (`fmt`, `validate`, `tflint`, Trivy) gates every PR.
- Provider versions pinned with `~>`; `.terraform.lock.hcl` committed for
  reproducible provider selection.
- For multiple environments, prefer **workspaces** or per-env `tfvars` +
  separate state keys.

---

## Repository layout

```
.
├── terraform/
│   ├── versions.tf                 # Terraform + provider pins, remote backend
│   ├── providers.tf                # azurerm features{}, subscription_id
│   ├── variables.tf                # inputs + RDP validation
│   ├── main.tf                     # all resources
│   ├── outputs.tf                  # IP, RDP, sensitive passwords
│   ├── terraform.tfvars.example    # copy to terraform.tfvars
│   ├── backend.hcl.example         # copy to backend.hcl (remote state config)
│   └── scripts/
│       ├── bootstrap.ps1.tftpl     # Stage 1 (templated)
│       └── configure-ad.ps1        # Stage 2
├── scripts/
│   ├── bootstrap-azure.sh          # one-time: state + OIDC + roles
│   └── verify-ad.ps1               # post-config checks (CI + manual)
├── .github/workflows/terraform.yml # validate / plan (PR) / apply (merge)
├── .pre-commit-config.yaml         # local fmt / tflint / trivy
├── CHANGELOG.md
├── CLAUDE.md
├── .gitignore
└── README.md
```

---

## Cleanup

```bash
cd terraform
terraform destroy
```

This deletes the resource group and everything in it.

> **Cost note:** the VM, Standard public IP and storage are **not** free-tier.
> Destroy the stack when you are done.

---

## Troubleshooting

- **Extension / Stage 1 logs (on the VM):**
  `C:\WindowsAzure\Logs\Plugins\Microsoft.Compute.CustomScriptExtension\<ver>\`
  and `C:\ad-lab\stage1.log`.
- **Stage 2 logs:** `C:\ad-lab\stage2.log`; success marker
  `C:\ad-lab\stage2-complete.marker`.
- **Promotion seems stuck:** it takes several minutes plus one reboot. Watch the
  VM **Serial Console** in the portal.
- **Locked out of RDP:** use **Run Command** or the **Serial Console** in the
  Azure portal to reset the Administrator password or inspect logs.
- **`subscription_id` error on plan:** set `ARM_SUBSCRIPTION_ID` or the
  `subscription_id` variable.
- **Re-run Stage 2 manually:**
  `powershell -ExecutionPolicy Bypass -File C:\ad-lab\configure-ad.ps1`.
```
