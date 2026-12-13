# Changelog
All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.0.1] - 2026-12-13
### Added
- Initial version of module: single-node k3s on an AWS EC2 instance (instance, security group and IAM role from `terraform-aws-ec2-instance` v6.4.1, Ubuntu AMI from the Canonical SSM parameter for the instance architecture, optional key pair and Elastic IP) with Argo CD, repo credentials, an app of apps and optionally the argocd-apps chart installed at first boot, optional WireGuard (config template + private key read from files)
- `data_volume`: dedicated EBS volume for the k3s local-path storage class (created in the subnet AZ, found by volume id, formatted if empty, mounted and set as `--default-local-storage-path`, required by `k3s.service`); survives instance replacement
- `argocd_repo_credentials[*].secret_ssm_parameter`: the secret part of a credential (deploy key, GitHub App private key, password) is read from an SSM SecureString by the instance at boot with its IAM role, so it stays out of variables, the Terraform state and the user data; the created role gets `ssm:GetParameter` on those parameters (`secret_kms_key_arn` adds `kms:Decrypt` for a customer key)
- `containerd_disable_apparmor`: containerd drop-in that runs containers without its AppArmor profile, for Ubuntu 26.04 where AppArmor 5 blocks containers from signalling themselves
