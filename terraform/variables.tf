variable "subscription_id" {
  description = "Azure subscription ID. Leave null to use ARM_SUBSCRIPTION_ID / the az CLI current subscription."
  type        = string
  default     = null
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "westus2"
}

variable "project_name" {
  description = "Project name. Used as a prefix for resource names and tags."
  type        = string
  default     = "windows-ad-lab"
}

variable "environment" {
  description = "Environment name (e.g. dev, lab, prod)."
  type        = string
  default     = "lab"
}

variable "owner" {
  description = "Value for the Owner tag."
  type        = string
  default     = "joao"
}

variable "vm_size" {
  description = "VM size. A Domain Controller needs >= 2 GB RAM; Standard_D2s_v3 (2 vCPU / 8 GB) has quota and capacity in westus2 (burstable B-series has 0 quota / capacity restrictions on a default subscription)."
  type        = string
  default     = "Standard_D2s_v3"
}

variable "image_sku" {
  description = "Windows Server 2022 image SKU. Options: 2022-datacenter-g2 (Gen2), 2022-datacenter (Gen1), 2022-datacenter-azure-edition."
  type        = string
  default     = "2022-datacenter-g2"
}

variable "os_disk_size_gb" {
  description = "OS disk size in GB. Must be >= the image default (127)."
  type        = number
  default     = 128
}

variable "admin_username" {
  description = "Bootstrap local admin for the VM (Azure forbids 'administrator'/'admin'). After DC promotion you log in as the built-in Administrator instead."
  type        = string
  default     = "azureadmin"
}

variable "allowed_rdp_cidr" {
  description = "CIDR/IP allowed to reach RDP (3389). Set this to YOUR public IP. Find it: curl -s https://api.ipify.org"
  type        = string

  validation {
    condition     = var.allowed_rdp_cidr != "0.0.0.0/0" && var.allowed_rdp_cidr != "*"
    error_message = "Refusing to expose RDP to the whole internet. Provide your own public IP (e.g. 203.0.113.10/32)."
  }
}

variable "domain_name" {
  description = "Active Directory domain FQDN to create (the new forest root)."
  type        = string
  default     = "corp.example.com"
}

variable "domain_netbios_name" {
  description = "NetBIOS name for the AD domain."
  type        = string
  default     = "CORP"
}

variable "vnet_cidr" {
  description = "CIDR block for the lab virtual network."
  type        = string
  default     = "10.30.0.0/16"
}

variable "subnet_cidr" {
  description = "CIDR block for the subnet."
  type        = string
  default     = "10.30.1.0/24"
}
