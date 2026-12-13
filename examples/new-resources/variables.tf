variable "region" {
  type        = string
  description = "AWS region."
  default     = "eu-central-1"
}

variable "ssh_public_key" {
  type        = string
  description = "Public key material, e.g. the content of ~/.ssh/id_ed25519.pub."
}

variable "admin_cidr" {
  type        = string
  description = "CIDR allowed to reach ssh and the k3s api."
  default     = "203.0.113.10/32"
}
