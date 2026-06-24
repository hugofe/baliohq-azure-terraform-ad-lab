output "resource_group" {
  description = "Resource group name."
  value       = azurerm_resource_group.this.name
}

output "vm_name" {
  description = "Name of the Domain Controller VM."
  value       = azurerm_windows_virtual_machine.dc.name
}

output "public_ip" {
  description = "Public IP of the Domain Controller (for RDP)."
  value       = azurerm_public_ip.this.ip_address
}

output "rdp_endpoint" {
  description = "RDP endpoint (host:port)."
  value       = "${azurerm_public_ip.this.ip_address}:3389"
}

output "rdp_username" {
  description = "Username for RDP. After promotion log in as the built-in domain Administrator, NOT the Azure bootstrap admin."
  value       = "${var.domain_netbios_name}\\Administrator"
}

output "admin_password" {
  description = "Password for the built-in Administrator (= domain Administrator after promotion) and the Azure bootstrap admin."
  value       = random_password.admin.result
  sensitive   = true
}

output "dsrm_password" {
  description = "Directory Services Restore Mode (DSRM) password."
  value       = random_password.dsrm.result
  sensitive   = true
}

output "test_user_password" {
  description = "Password for the created test user (testuser)."
  value       = random_password.test_user.result
  sensitive   = true
}

output "storage_account_name" {
  description = "Name of the created storage account."
  value       = azurerm_storage_account.this.name
}

output "storage_container_name" {
  description = "Name of the blob container."
  value       = azurerm_storage_container.scripts.name
}
