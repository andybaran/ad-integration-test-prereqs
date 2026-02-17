variable "region" {
  type        = string
  description = "The AWS region to deploy to."
  default     = "us-east-2"
}

variable "prefix" {
  type        = string
  description = "Prefix to use for naming AWS resources."
}

variable "test_client_ip" {
  type        = string
  description = "IP address of the test client machine (for LDAP/RDP access). Leave empty to only allow TFC runner IP."
  default     = ""
}

variable "domain_controller_instance_type" {
  type        = string
  description = "The AWS instance type for the domain controller."
  default     = "m7i-flex.xlarge"
}

variable "root_block_device_size" {
  type        = number
  description = "The volume size of the root block device in GB."
  default     = 128
}

variable "active_directory_domain" {
  type        = string
  description = "The FQDN for the Active Directory domain."
  default     = "mydomain.local"
}

variable "active_directory_netbios_name" {
  type        = string
  description = "The NetBIOS name for the domain."
  default     = "mydomain"
}
