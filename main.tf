terraform {
  cloud {
    organization = "andybaran"
    workspaces {
      name = "ldap-ad-integration-test"
    }
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.73"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = var.region
}

# ---- Networking ----
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# ---- Get caller IP for allowlisting ----
data "http" "my_public_ip" {
  url = "http://ipv4.icanhazip.com"
}

locals {
  my_ip        = trimspace(data.http.my_public_ip.response_body)
  allowlist_ips = compact([
    "${local.my_ip}/32",
    var.test_client_ip != "" ? "${var.test_client_ip}/32" : "",
  ])
}

# ---- Key Pair ----
resource "tls_private_key" "rsa-4096-key" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "aws_key_pair" "rdp-key" {
  key_name   = "${var.prefix}-RDPKey"
  public_key = tls_private_key.rsa-4096-key.public_key_openssh
}

# ---- Security Groups ----
resource "aws_security_group" "dc_access" {
  name   = "${var.prefix}-dc-access"
  vpc_id = data.aws_vpc.default.id

  # RDP
  ingress {
    from_port   = 3389
    to_port     = 3389
    protocol    = "tcp"
    cidr_blocks = local.allowlist_ips
  }

  ingress {
    from_port   = 3389
    to_port     = 3389
    protocol    = "udp"
    cidr_blocks = local.allowlist_ips
  }

  # Kerberos
  ingress {
    from_port   = 88
    to_port     = 88
    protocol    = "tcp"
    cidr_blocks = local.allowlist_ips
  }

  ingress {
    from_port   = 88
    to_port     = 88
    protocol    = "udp"
    cidr_blocks = local.allowlist_ips
  }

  # LDAP
  ingress {
    from_port   = 389
    to_port     = 389
    protocol    = "tcp"
    cidr_blocks = local.allowlist_ips
  }

  # LDAPS
  ingress {
    from_port   = 636
    to_port     = 636
    protocol    = "tcp"
    cidr_blocks = local.allowlist_ips
  }

  # WinRM (for remote PowerShell provisioning)
  ingress {
    from_port   = 5985
    to_port     = 5986
    protocol    = "tcp"
    cidr_blocks = local.allowlist_ips
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "allow_all_internal" {
  name   = "${var.prefix}-allow-all-internal"
  vpc_id = data.aws_vpc.default.id

  ingress {
    from_port = 0
    to_port   = 0
    protocol  = "-1"
    self      = true
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ---- DSRM Password ----
resource "random_string" "DSRMPassword" {
  length           = 8
  override_special = "."
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
}

# ---- Test User Passwords ----
# AD default password policy: min 7 chars, 3 of 4 categories (upper, lower, digit, special)
resource "random_password" "test_user_password" {
  for_each         = toset(["svc-rotate-a", "svc-rotate-b", "svc-single", "svc-lib"])
  length           = 24
  special          = true
  override_special = "!@#$%&*"
  min_lower        = 2
  min_upper        = 2
  min_numeric      = 2
  min_special      = 2
}

# ---- Windows Server 2022 AMI ----
data "aws_ami" "windows_2022" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["Windows_Server-2022-English-Full-Base-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ---- Domain Controller Instance ----
resource "aws_instance" "domain_controller" {
  ami                    = data.aws_ami.windows_2022.id
  instance_type          = var.domain_controller_instance_type
  vpc_security_group_ids = [aws_security_group.dc_access.id, aws_security_group.allow_all_internal.id]
  subnet_id              = data.aws_subnets.default.ids[0]
  key_name               = aws_key_pair.rdp-key.key_name

  root_block_device {
    volume_type           = "gp2"
    volume_size           = var.root_block_device_size
    delete_on_termination = "true"
  }

  user_data_replace_on_change = true

  user_data = <<EOF
                <powershell>
                  # Check if this is a post-promotion reboot (AD DS is running)
                  $ADDSRunning = Get-Service NTDS -ErrorAction SilentlyContinue
                  if ($ADDSRunning -and $ADDSRunning.Status -eq 'Running') {
                    # Post-promotion boot: install AD CS to enable LDAPS on port 636
                    $AdcsFeature = Get-WindowsFeature -Name ADCS-Cert-Authority
                    if (-not $AdcsFeature.Installed) {
                      Install-WindowsFeature -Name ADCS-Cert-Authority -IncludeManagementTools
                      Install-AdcsCertificationAuthority -CAType EnterpriseRootCA -CryptoProviderName "RSA#Microsoft Software Key Storage Provider" -KeyLength 2048 -HashAlgorithmName SHA256 -ValidityPeriod Years -ValidityPeriodUnits 5 -Force
                      Restart-Service NTDS -Force
                    }

                    # Create test service accounts for integration testing
                    Import-Module ActiveDirectory
                    $testUsers = @{
                      "svc-rotate-a" = "${random_password.test_user_password["svc-rotate-a"].result}"
                      "svc-rotate-b" = "${random_password.test_user_password["svc-rotate-b"].result}"
                      "svc-single"   = "${random_password.test_user_password["svc-single"].result}"
                      "svc-lib"      = "${random_password.test_user_password["svc-lib"].result}"
                    }
                    foreach ($user in $testUsers.GetEnumerator()) {
                      if (-not (Get-ADUser -Filter "sAMAccountName -eq '$($user.Key)'" -ErrorAction SilentlyContinue)) {
                        $secPw = ConvertTo-SecureString $user.Value -AsPlainText -Force
                        New-ADUser -Name $user.Key `
                          -SamAccountName $user.Key `
                          -UserPrincipalName "$($user.Key)@${var.active_directory_domain}" `
                          -AccountPassword $secPw `
                          -Enabled $true `
                          -PasswordNeverExpires $true `
                          -CannotChangePassword $false `
                          -Path "CN=Users,DC=${join(",DC=", split(".", var.active_directory_domain))}"
                      }
                    }
                  } else {
                    # First boot: promote to domain controller
                    $password = ConvertTo-SecureString ${random_string.DSRMPassword.result} -AsPlainText -Force
                    Add-WindowsFeature -name ad-domain-services -IncludeManagementTools
                    Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0" -Name "AuditReceivingNTLMTraffic" -Value 1
                    Install-ADDSForest -CreateDnsDelegation:$false -DomainMode Win2012R2 -DomainName ${var.active_directory_domain} -DomainNetbiosName ${var.active_directory_netbios_name} -ForestMode Win2012R2 -InstallDns:$true -SafeModeAdministratorPassword $password -Force:$true
                  }
                </powershell>
                <persist>true</persist>
              EOF

  metadata_options {
    http_endpoint          = "enabled"
    instance_metadata_tags = "enabled"
  }
  get_password_data = true
}

# ---- Elastic IP ----
resource "aws_eip" "domain_controller_eip" {
  domain   = "vpc"
  instance = aws_instance.domain_controller.id

  tags = {
    Name = "${var.prefix}-dc-eip"
  }

  depends_on = [aws_instance.domain_controller]
}

locals {
  password = rsadecrypt(aws_instance.domain_controller.password_data, tls_private_key.rsa-4096-key.private_key_pem)
}
