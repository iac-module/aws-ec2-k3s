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

variable "wireguard_private_key_file" {
  type        = string
  description = "File with the private key of the server, generated with `wg genkey`. Keep it outside the repo."
  default     = "~/.config/wireguard/aws-k3s.key"
}

variable "laptop_public_key" {
  type        = string
  description = "Public key of the peer, `wg pubkey < laptop.key`."
}
