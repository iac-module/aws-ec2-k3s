variable "region" {
  type        = string
  description = "AWS region."
  default     = "eu-central-1"
}

variable "subnet_id" {
  type        = string
  description = "Existing private subnet with outbound internet access (NAT gateway)."
}

variable "security_group_id" {
  type        = string
  description = "Existing security group (needs outbound https)."
}

variable "iam_instance_profile" {
  type        = string
  description = "Existing instance profile with the AmazonSSMManagedInstanceCore policy."
}
