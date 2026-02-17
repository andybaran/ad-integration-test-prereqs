# AD Domain Controller for LDAP Integration Testing

This Terraform configuration deploys a Windows Server 2022 Active Directory Domain Controller
in AWS with AD Certificate Services (AD CS) for LDAPS support. It is used to run integration
tests for the Vault LDAP secrets engine dual-account rotation feature.

## Architecture

- **EC2 Instance**: Windows Server 2022, `m7i-flex.xlarge`, 128 GB root volume
- **Elastic IP**: Stable public IP for testing
- **Two-phase boot** via `<persist>true</persist>` in user_data:
  1. First boot: Installs AD DS, promotes to Domain Controller, auto-reboots
  2. Second boot: Installs AD CS (Enterprise Root CA), restarts NTDS → enables LDAPS on port 636, then creates test service accounts
- **Test Users**: 4 service accounts (`svc-rotate-a`, `svc-rotate-b`, `svc-single`, `svc-lib`) created automatically with random passwords
- **Security Groups**: RDP (3389), Kerberos (88), LDAP (389), LDAPS (636), WinRM (5985-5986)

## Prerequisites

- **Terraform Cloud**: Org `andybaran`, project "ldap stack" (`prj-buT8QdGNeJLxUgW6`)
- **AWS credentials**: Provided by the "doormat" variable set attached to the project
- **TFC token**: Stored in `~/.terraform.d/credentials.tfrc.json`

## Deployment

### 1. Set workspace variables in TFC

The workspace `ldap-ad-integration-test` should have these variables:
- `prefix` = `ldap-dual-acct-test` (terraform var)
- `region` = `us-east-2` (terraform var)
- `test_client_ip` = `<your-public-ip>` (terraform var) — get via `curl -s ipv4.icanhazip.com`

### 2. Init and apply

```bash
cd ad-integration-test-prereqs
terraform init
terraform apply -auto-approve
```

### 3. Wait for DC boot (~15-20 minutes)

The DC needs time for the two-phase boot process. Wait at least 15 minutes after apply completes.

### 4. Verify connectivity

```bash
DC_IP=$(terraform output -raw public_ip_address)

# Test LDAPS (with cert)
echo | openssl s_client -connect $DC_IP:636 2>/dev/null | head -5

# Test LDAP bind
ADMIN_PW=$(terraform output -raw password)
LDAPTLS_REQCERT=never ldapsearch -H ldaps://$DC_IP -D "CN=Administrator,CN=Users,DC=mydomain,DC=local" \
  -w "$ADMIN_PW" -b "CN=Users,DC=mydomain,DC=local" "(sAMAccountName=svc-rotate-a)" sAMAccountName
```

### 5. View test user credentials

```bash
# Show all test users and their passwords
terraform output test_users

# Show ready-to-export env vars for running tests
terraform output -raw ad_test_env_vars
```

## Running Integration Tests

```bash
cd /path/to/vault-plugin-secrets-openldap

# Option 1: Use the ready-made env var output
eval "$(cd /path/to/ad-integration-test-prereqs && terraform output -raw ad_test_env_vars)"

# Option 2: Set env vars manually
DC_IP=$(cd /path/to/ad-integration-test-prereqs && terraform output -raw public_ip_address)
ADMIN_PW=$(cd /path/to/ad-integration-test-prereqs && terraform output -raw password)

AD_URL="ldaps://$DC_IP" \
AD_BIND_DN="CN=Administrator,CN=Users,DC=mydomain,DC=local" \
AD_BIND_PW="$ADMIN_PW" \
AD_USER_DN="CN=Users,DC=mydomain,DC=local" \
AD_DOMAIN="DC=mydomain,DC=local" \
go test -v -run "TestAD_" -timeout 300s
```

### Expected test results

| Test | Duration | Description |
|------|----------|-------------|
| `TestAD_SingleAccountRotation` | ~2s | Single-account rotation with bind verification |
| `TestAD_DualAccountRotation` | ~3s | Dual-account rotation, grace period, both accounts bindable |
| `TestAD_DualAccountRotation_SecondRotation` | ~19s | Full A→B→A cycle with grace period expiry |
| `TestAD_DualAccountUsernameOnlyMode` | ~1s | Username-based (no DN) dual-account mode |
| `TestAD_LibrarySetConflict` | ~1s | Library set ↔ dual-account username conflict prevention |

## Test Users

The following service accounts are created automatically during the DC's second boot:

| Username | Purpose |
|----------|---------|
| `svc-rotate-a` | Account A in dual-account rotation pairs |
| `svc-rotate-b` | Account B in dual-account rotation pairs |
| `svc-single` | Single-account rotation baseline |
| `svc-lib` | Library set (check-in/check-out) conflict testing |

All accounts are created with:
- Random 24-character passwords (output via `terraform output test_users`)
- `PasswordNeverExpires = $true`
- `Enabled = $true`
- Located in `CN=Users,DC=mydomain,DC=local`

> **Note**: The tests rotate these passwords immediately, so the initial passwords are only used
> for the first bind verification. After the first test run, the passwords will have been changed
> by Vault.

## Cleanup

```bash
cd ad-integration-test-prereqs
terraform destroy -auto-approve
```

## Notes

- **AD OldPasswordAllowedPeriod**: AD does not immediately invalidate old passwords. There is a
  ~60 minute window where old passwords may still work. This is AD behavior, not a plugin issue.
- **LDAPS self-signed cert**: The AD CS installs an Enterprise Root CA with a self-signed cert.
  Vault config must use `insecure_tls: true` when connecting.
- **Schema**: Must use `schema: ad` in the Vault LDAP config — AD uses `unicodePwd` attribute
  which must be UTF-16LE encoded and wrapped in quotes.
- **UserAttr**: Set to `sAMAccountName` for username-based lookups. Default for AD schema is
  `userPrincipalName` which also works but requires full UPN (e.g., `svc-rotate-a@mydomain.local`).
- **Port 389 on host**: If port 389 is already in use on the test machine (e.g., by macOS Open Directory),
  this won't affect the tests since they connect to the remote DC.

## TFC Workspace Details

- **Org**: `andybaran`
- **Project**: "ldap stack" (`prj-buT8QdGNeJLxUgW6`)
- **Workspace**: `ldap-ad-integration-test` (`ws-ghyByg7jicbDC4eM`)
- **Variable Sets**: "doormat" (AWS creds), "vault" (vault_license_key — generates harmless warning)
