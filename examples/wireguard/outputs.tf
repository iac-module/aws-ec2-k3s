output "public_ip" {
  description = "Public IPv4 address of the instance."
  value       = module.k3s.public_ip
}

output "wireguard_endpoint" {
  description = "Endpoint to put into the peer config."
  value       = module.k3s.wireguard_endpoint
}
