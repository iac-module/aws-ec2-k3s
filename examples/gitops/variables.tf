variable "region" {
  type        = string
  description = "AWS region."
  default     = "eu-central-1"
}

variable "subnet_id" {
  type        = string
  description = "Public subnet to launch the instance in."
}

variable "ssh_public_key" {
  type        = string
  description = "Public key material, e.g. the content of ~/.ssh/id_ed25519.pub."
}

variable "gitops_repo_url" {
  type        = string
  description = "Private git repo with the cluster manifests (ssh url, because a deploy key is used)."
  default     = "git@github.com:my-org/devops-k8s-core.git"
}

variable "gitops_deploy_key_ssm_parameter" {
  type        = string
  description = "SSM SecureString holding the private half of a read-only deploy key of gitops_repo_url, e.g. created with: aws ssm put-parameter --type SecureString --name /k3s-gitops/deploy-key --value file://deploy_key"
  default     = "/k3s-gitops/deploy-key"
}
