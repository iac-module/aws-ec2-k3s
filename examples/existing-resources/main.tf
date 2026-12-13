provider "aws" {
  region = var.region
}

# private subnet, existing security group and instance profile, no ssh key: reached through SSM only. k3s only, no Argo CD.
module "k3s" {
  source = "../.."

  name          = "k3s-single"
  instance_type = "t3.medium" # x86: the amd64 Ubuntu AMI is picked automatically

  subnet_id                   = var.subnet_id
  associate_public_ip_address = false

  create_key_pair = false

  create_security_group  = false
  vpc_security_group_ids = [var.security_group_id]

  # must allow AmazonSSMManagedInstanceCore for the ssm_* outputs to work
  create_iam_instance_profile = false
  iam_instance_profile        = var.iam_instance_profile

  k3s_version    = "v1.36.5+k3s1"
  k3s_extra_args = ["--disable=traefik"]

  argocd = {
    enabled = false
  }
}
