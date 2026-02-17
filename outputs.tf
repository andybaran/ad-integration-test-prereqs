output "private_key" {
  value     = nonsensitive(tls_private_key.rsa-4096-key.private_key_pem)
  sensitive = false
}

output "public_dns_address" {
  value = aws_eip.domain_controller_eip.public_dns
}

output "public_ip_address" {
  value = aws_eip.domain_controller_eip.public_ip
}

output "password" {
  value     = nonsensitive(local.password)
  sensitive = false
}

output "domain_name" {
  value = var.active_directory_domain
}

output "netbios_name" {
  value = var.active_directory_netbios_name
}

# ---- Test User Outputs ----
output "test_users" {
  description = "Test service account usernames and initial passwords for AD integration tests"
  value = {
    for name, pw in random_password.test_user_password : name => {
      username = name
      password = nonsensitive(pw.result)
      dn       = "CN=${name},CN=Users,DC=${join(",DC=", split(".", var.active_directory_domain))}"
    }
  }
  sensitive = false
}

output "ad_test_env_vars" {
  description = "Ready-to-export environment variables for running AD integration tests"
  value       = <<-ENVVARS
    export AD_URL="ldaps://${aws_eip.domain_controller_eip.public_ip}"
    export AD_BIND_DN="CN=Administrator,CN=Users,DC=${join(",DC=", split(".", var.active_directory_domain))}"
    export AD_BIND_PW="${nonsensitive(local.password)}"
    export AD_USER_DN="CN=Users,DC=${join(",DC=", split(".", var.active_directory_domain))}"
    export AD_DOMAIN="DC=${join(",DC=", split(".", var.active_directory_domain))}"
  ENVVARS
  sensitive   = false
}
