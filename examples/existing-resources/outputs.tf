output "instance_id" {
  description = "ID of the instance."
  value       = module.k3s.instance_id
}

output "ssm_kubeconfig_command" {
  description = "Command that prints the kubeconfig through Session Manager."
  value       = module.k3s.ssm_kubeconfig_command
}

output "ssm_api_port_forward_command" {
  description = "Command that forwards the k3s api to localhost:6443."
  value       = module.k3s.ssm_api_port_forward_command
}
