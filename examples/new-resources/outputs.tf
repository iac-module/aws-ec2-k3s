output "public_ip" {
  description = "Public IPv4 address of the instance."
  value       = module.k3s.public_ip
}

output "kubeconfig_command" {
  description = "Command that writes the kubeconfig to ./k3s.yaml."
  value       = module.k3s.kubeconfig_command
}

output "argocd_admin_password_command" {
  description = "Command that prints the initial Argo CD admin password."
  value       = module.k3s.argocd_admin_password_command
}

output "argocd_port_forward_command" {
  description = "Command that exposes the Argo CD UI on https://localhost:8080."
  value       = module.k3s.argocd_port_forward_command
}
