###############################################################################
# Locals
###############################################################################

locals {
  tags = {
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "Terraform"
  }

  # Resource names follow the Microsoft Cloud Adoption Framework abbreviation
  # convention: <resource-type-abbreviation>-<workload>. See
  # https://learn.microsoft.com/azure/cloud-adoption-framework/ready/azure-best-practices/resource-abbreviations
  names = {
    resource_group = "rg-${var.project_name}"
    vnet           = "vnet-${var.project_name}"
    subnet         = "snet-${var.project_name}"
    nsg            = "nsg-${var.project_name}"
    public_ip      = "pip-${var.project_name}"
    nic            = "nic-${var.project_name}"
    vm             = "vm-${var.project_name}"
  }

  # Storage account names are special: 3-24 chars, lowercase letters and digits
  # only (no hyphens), globally unique, and they reject reserved/trademarked
  # words like "windows". CAF abbreviation is "st"; the project prefix is
  # sanitized ("windows" -> "win") and a random suffix keeps it globally unique.
  sa_base = substr(replace(replace(lower("st${var.project_name}"), "/[^a-z0-9]/", ""), "windows", "win"), 0, 18)

  # Stage 1 script rendered with injected values. Stage 2 (configure-ad.ps1) is
  # embedded as base64 and written to disk by Stage 1.
  bootstrap_script = templatefile("${path.module}/scripts/bootstrap.ps1.tftpl", {
    domain_name          = var.domain_name
    domain_netbios_name  = var.domain_netbios_name
    dsrm_password        = random_password.dsrm.result
    test_user_password   = random_password.test_user.result
    admin_password       = random_password.admin.result
    configure_script_b64 = base64encode(file("${path.module}/scripts/configure-ad.ps1"))
  })
}

###############################################################################
# Resource Group
###############################################################################

resource "azurerm_resource_group" "this" {
  name     = local.names.resource_group
  location = var.location
  tags     = local.tags
}

###############################################################################
# Networking
###############################################################################

resource "azurerm_virtual_network" "this" {
  name                = local.names.vnet
  address_space       = [var.vnet_cidr]
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

resource "azurerm_subnet" "this" {
  name                 = local.names.subnet
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [var.subnet_cidr]
}

###############################################################################
# Network Security Group - RDP only, from a trusted CIDR (the AWS SG equivalent)
###############################################################################

resource "azurerm_network_security_group" "this" {
  name                = local.names.nsg
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

resource "azurerm_network_security_rule" "rdp" {
  name                        = "Allow-RDP"
  priority                    = 1000
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "3389"
  source_address_prefix       = var.allowed_rdp_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.this.name
  network_security_group_name = azurerm_network_security_group.this.name
}

resource "azurerm_subnet_network_security_group_association" "this" {
  subnet_id                 = azurerm_subnet.this.id
  network_security_group_id = azurerm_network_security_group.this.id
}

###############################################################################
# Public IP + NIC
###############################################################################

resource "azurerm_public_ip" "this" {
  name                = local.names.public_ip
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_network_interface" "this" {
  name                = local.names.nic
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.this.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.this.id
  }
}

###############################################################################
# Secrets - generated, never hardcoded
###############################################################################

resource "random_password" "admin" {
  length           = 20
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "!@#$%^&*()-_=+"
}

resource "random_password" "dsrm" {
  length           = 20
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "!@#$%^&*()-_=+"
}

resource "random_password" "test_user" {
  length           = 20
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "!@#$%^&*()-_=+"
}

###############################################################################
# Windows Server 2022 VM - promoted to Domain Controller via the extension
###############################################################################

resource "azurerm_windows_virtual_machine" "dc" {
  name                = local.names.vm
  computer_name       = "DC01" # Windows hostname must be <= 15 chars
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  size                = var.vm_size
  admin_username      = var.admin_username
  admin_password      = random_password.admin.result
  tags                = local.tags

  network_interface_ids = [azurerm_network_interface.this.id]

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = var.os_disk_size_gb
  }

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = var.image_sku
    version   = "latest"
  }
}

###############################################################################
# Storage Account + container (the AWS S3 bucket equivalent).
# Also hosts the bootstrap script the extension downloads.
###############################################################################

resource "random_string" "sa_suffix" {
  length  = 6
  upper   = false
  special = false
}

resource "azurerm_storage_account" "this" {
  name                            = "${local.sa_base}${random_string.sa_suffix.result}"
  resource_group_name             = azurerm_resource_group.this.name
  location                        = azurerm_resource_group.this.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  allow_nested_items_to_be_public = false
  tags                            = local.tags

  blob_properties {
    versioning_enabled = true
  }
}

resource "azurerm_storage_container" "scripts" {
  name                  = "scripts"
  storage_account_name  = azurerm_storage_account.this.name
  container_access_type = "private"
}

resource "azurerm_storage_blob" "bootstrap" {
  name                   = "bootstrap.ps1"
  storage_account_name   = azurerm_storage_account.this.name
  storage_container_name = azurerm_storage_container.scripts.name
  type                   = "Block"
  source_content         = local.bootstrap_script
}

# Stable start time so the SAS (and therefore the extension) does not change on
# every apply, which would otherwise try to re-run promotion.
resource "time_static" "sas" {}

data "azurerm_storage_account_blob_container_sas" "scripts" {
  connection_string = azurerm_storage_account.this.primary_connection_string
  container_name    = azurerm_storage_container.scripts.name
  https_only        = true
  start             = time_static.sas.rfc3339
  expiry            = timeadd(time_static.sas.rfc3339, "8760h") # +1 year

  permissions {
    read   = true
    add    = false
    create = false
    write  = false
    delete = false
    list   = false
  }
}

###############################################################################
# Custom Script Extension - runs Stage 1 (downloaded from the blob over SAS)
###############################################################################

resource "azurerm_virtual_machine_extension" "bootstrap" {
  name                       = "ad-bootstrap"
  virtual_machine_id         = azurerm_windows_virtual_machine.dc.id
  publisher                  = "Microsoft.Compute"
  type                       = "CustomScriptExtension"
  type_handler_version       = "1.10"
  auto_upgrade_minor_version = true
  tags                       = local.tags

  # A hash of the rendered script in public settings makes the extension re-run
  # when the script changes (the blob URL stays constant). The idempotent Stage
  # 1 then re-applies configuration without re-promoting. The hash is not
  # sensitive; the actual secrets stay in protected_settings (encrypted).
  settings = jsonencode({
    scriptHash = md5(local.bootstrap_script)
  })

  # fileUris + SAS kept in protected settings so the token is encrypted at rest.
  protected_settings = jsonencode({
    fileUris         = ["${azurerm_storage_blob.bootstrap.url}${data.azurerm_storage_account_blob_container_sas.scripts.sas}"]
    commandToExecute = "powershell.exe -ExecutionPolicy Unrestricted -File bootstrap.ps1"
  })
}
