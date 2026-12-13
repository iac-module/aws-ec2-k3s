provider "aws" {
  region = var.region
}

# k3s instance that also runs a WireGuard endpoint, e.g. to reach the k3s api without exposing 6443 to the internet.
module "k3s" {
  source = "../.."

  name           = "k3s-wg"
  ssh_public_key = var.ssh_public_key
  subnet_id      = var.subnet_id
  create_eip     = true # peers need a stable endpoint

  # also accept the vpn address on the k3s api certificate
  k3s_tls_san = ["10.8.0.1"]

  wireguard = {
    enabled          = true
    config_template  = "${path.module}/wg0.conf.tftpl"
    private_key_file = pathexpand(var.wireguard_private_key_file)
    template_vars    = { laptop_public_key = var.laptop_public_key }
    ip_forward       = true
    # the udp port is opened in the created security group for everybody by default; restrict it with source_cidrs
  }
}
