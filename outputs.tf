output "instance_id" {
  description = "ID of the instance."
  value       = module.ec2_instance.id
}

output "instance_arn" {
  description = "ARN of the instance."
  value       = module.ec2_instance.arn
}

output "ami" {
  description = "AMI the instance was launched from."
  value       = module.ec2_instance.ami
}

output "availability_zone" {
  description = "Availability zone of the instance."
  value       = module.ec2_instance.availability_zone
}

output "private_ip" {
  description = "Private IPv4 address of the instance."
  value       = module.ec2_instance.private_ip
}

output "public_ip" {
  description = "Public IPv4 address: the Elastic IP when create_eip is true, else the auto-assigned one (null without)."
  value       = local.public_ip
}

output "public_dns" {
  description = "Public DNS name of the instance (needs DNS hostnames enabled in the VPC)."
  value       = module.ec2_instance.public_dns
}

output "ipv6_addresses" {
  description = "IPv6 addresses of the instance."
  value       = module.ec2_instance.ipv6_addresses
}

output "data_volume_id" {
  description = "ID of the data volume of the local-path storage class, null when data_volume is disabled."
  value       = local.dv_enabled ? aws_ebs_volume.data[0].id : null
}

output "eip_allocation_id" {
  description = "Allocation ID of the Elastic IP, null when create_eip is false."
  value       = var.create_eip ? aws_eip.this[0].allocation_id : null
}

output "key_name" {
  description = "Name of the key pair of the instance (created or existing), null without one."
  value       = local.key_name
}

output "security_group_id" {
  description = "ID of the created security group, null when create_security_group is false."
  value       = module.ec2_instance.security_group_id
}

output "iam_role_name" {
  description = "Name of the created IAM role, null when create_iam_instance_profile is false."
  value       = module.ec2_instance.iam_role_name
}

output "iam_role_arn" {
  description = "ARN of the created IAM role, null when create_iam_instance_profile is false."
  value       = module.ec2_instance.iam_role_arn
}

output "iam_instance_profile_arn" {
  description = "ARN of the created instance profile, null when create_iam_instance_profile is false."
  value       = module.ec2_instance.iam_instance_profile_arn
}

output "kubeconfig_command" {
  description = "Command that writes a kubeconfig pointing at the public IPv4 to ./k3s.yaml (over ssh). Available once k3s is up (1-3 minutes after the instance is created). Null without a public IPv4 or an ssh key."
  value       = local.public_ip != null && local.has_ssh ? "ssh ${var.ssh_user}@${local.public_ip} sudo cat /etc/rancher/k3s/k3s.yaml | sed 's/127.0.0.1/${local.public_ip}/' > k3s.yaml" : null
}

output "ssm_kubeconfig_command" {
  description = "Command that prints the kubeconfig through Session Manager (no ssh, no public IP needed; strip the session banner lines). Null when ssm_enabled is false."
  value       = var.ssm_enabled ? "aws ssm start-session --region ${local.region} --target ${module.ec2_instance.id} --document-name AWS-StartInteractiveCommand --parameters command='sudo cat /etc/rancher/k3s/k3s.yaml'" : null
}

output "ssm_api_port_forward_command" {
  description = "Command that forwards the k3s api to localhost:6443 through Session Manager, the kubeconfig works unchanged then (server 127.0.0.1). Null when ssm_enabled is false."
  value       = var.ssm_enabled ? "aws ssm start-session --region ${local.region} --target ${module.ec2_instance.id} --document-name AWS-StartPortForwardingSession --parameters portNumber=6443,localPortNumber=6443" : null
}

output "argocd_namespace" {
  description = "Namespace Argo CD is installed into, null when Argo CD is disabled."
  value       = var.argocd.enabled ? var.argocd.namespace : null
}

output "argocd_admin_password_command" {
  description = "Command that prints the initial Argo CD admin password (kubectl must use the kubeconfig from kubeconfig_command). Null when Argo CD is disabled."
  value       = var.argocd.enabled ? "kubectl -n ${var.argocd.namespace} get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d" : null
}

output "argocd_port_forward_command" {
  description = "Command that exposes the Argo CD UI on https://localhost:8080. Null when Argo CD is disabled."
  value       = var.argocd.enabled ? "kubectl -n ${var.argocd.namespace} port-forward svc/${local.argocd_fullname}-server 8080:443" : null
}

output "wireguard_endpoint" {
  description = "Endpoint (public IPv4:port) peers connect to. Null when WireGuard is disabled or the instance has no public IPv4."
  value       = var.wireguard.enabled && local.public_ip != null ? "${local.public_ip}:${var.wireguard.listen_port}" : null
}
