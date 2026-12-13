variable "name" {
  type        = string
  description = "Name of the instance (Name tag), also used for the created key pair, security group and IAM role."
}

variable "region" {
  type        = string
  description = "Region of every resource. Defaults to the region of the provider."
  default     = null
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every created resource."
  default     = {}
}

variable "instance_tags" {
  type        = map(string)
  description = "Additional tags for the instance only."
  default     = {}
}

###############################################################################
# Key pair
###############################################################################
variable "create_key_pair" {
  type        = bool
  description = "Create an EC2 key pair from ssh_public_key. Set to false to use an existing key_name, or none at all (SSM only)."
  default     = true
}

variable "ssh_public_key" {
  type        = string
  description = "Public key material for the new key pair. Required when create_key_pair is true."
  default     = null

  validation {
    condition     = !var.create_key_pair || var.ssh_public_key != null
    error_message = "ssh_public_key must be set when create_key_pair is true."
  }
}

variable "key_pair_name" {
  type        = string
  description = "Name of the created key pair. Defaults to the value of name."
  default     = null
}

variable "key_name" {
  type        = string
  description = "Name of an existing EC2 key pair. Used when create_key_pair is false; null means no ssh key (reach the instance through SSM)."
  default     = null
}

###############################################################################
# Instance
###############################################################################
variable "instance_type" {
  type        = string
  description = "Instance type (e.g. t4g.medium - ARM Graviton 2 vCPU / 4 GB, t3.medium, m7g.large). k3s with Argo CD needs at least 4 GB of memory."
  default     = "t4g.medium"
}

variable "ubuntu_release" {
  type        = string
  description = "Ubuntu release of the AMI (e.g. 26.04, 24.04). The architecture (arm64 / amd64) follows instance_type. Ignored when ami or ami_ssm_parameter is set."
  default     = "26.04"
}

variable "ami_ssm_parameter" {
  type        = string
  description = "SSM parameter holding the AMI id. Defaults to the Canonical parameter of ubuntu_release for the architecture of instance_type."
  default     = null
}

variable "ami" {
  type        = string
  description = "AMI id. Takes precedence over ami_ssm_parameter / ubuntu_release. The install expects a systemd distro with cloud-init and curl."
  default     = null
}

variable "ignore_ami_changes" {
  type        = bool
  description = "Ignore AMI changes. The SSM parameter points at the latest image, so without this every new Ubuntu build would replace the instance (and the cluster)."
  default     = true
}

variable "subnet_id" {
  type        = string
  description = "Subnet to launch the instance in. The security group is created in its VPC."
}

variable "private_ip" {
  type        = string
  description = "Fixed private IPv4 inside subnet_id. Auto-assigned when null."
  default     = null
}

variable "associate_public_ip_address" {
  type        = bool
  description = "Assign an auto-assigned public IPv4 (it changes on stop / start, see create_eip). Null keeps the setting of the subnet."
  default     = null
}

variable "create_eip" {
  type        = bool
  description = "Create an Elastic IP and associate it with the instance. Its address is added to the k3s api certificate and stays across stop / start."
  default     = false
}

variable "ipv6_address_count" {
  type        = number
  description = "Number of IPv6 addresses for the primary network interface (the subnet needs an IPv6 cidr)."
  default     = null
}

variable "vpc_security_group_ids" {
  type        = list(string)
  description = "Existing security groups to attach, in addition to the created one (if any)."
  default     = []
}

variable "placement_group" {
  type        = string
  description = "Name of an existing placement group."
  default     = null
}

variable "root_block_device" {
  type = object({
    delete_on_termination = optional(bool)
    encrypted             = optional(bool, true)
    iops                  = optional(number)
    kms_key_id            = optional(string)
    tags                  = optional(map(string))
    throughput            = optional(number)
    size                  = optional(number, 30)
    type                  = optional(string, "gp3")
  })
  description = "Root volume. It holds the container images and the local-path volumes of k3s."
  default     = {}
}

variable "ebs_volumes" {
  type = map(object({
    encrypted                      = optional(bool, true)
    final_snapshot                 = optional(bool)
    iops                           = optional(number)
    kms_key_id                     = optional(string)
    size                           = optional(number)
    snapshot_id                    = optional(string)
    tags                           = optional(map(string), {})
    throughput                     = optional(number)
    type                           = optional(string, "gp3")
    device_name                    = optional(string)
    force_detach                   = optional(bool)
    skip_destroy                   = optional(bool)
    stop_instance_before_detaching = optional(bool)
  }))
  description = "Additional EBS volumes, keyed by device name (or set device_name). They are attached but not formatted or mounted, see data_volume for a volume k3s uses."
  default     = null
}

variable "metadata_options" {
  type = object({
    http_endpoint               = optional(string, "enabled")
    http_protocol_ipv6          = optional(string)
    http_put_response_hop_limit = optional(number, 1)
    http_tokens                 = optional(string, "required")
    instance_metadata_tags      = optional(string)
  })
  description = "Instance metadata service. The default (IMDSv2 only, hop limit 1) keeps pods away from it, and with it from the user data (see the README)."
  default     = {}
}

variable "monitoring" {
  type        = bool
  description = "Enable detailed (1 minute) CloudWatch monitoring."
  default     = null
}

variable "cpu_credits" {
  type        = string
  description = "Credit option of burstable (t*) instances: standard or unlimited. Null keeps the AWS default (unlimited for t3 / t4g)."
  default     = null
}

variable "instance_market_options" {
  type = object({
    market_type = optional(string)
    spot_options = optional(object({
      instance_interruption_behavior = optional(string)
      max_price                      = optional(string)
      spot_instance_type             = optional(string)
      valid_until                    = optional(string)
    }))
  })
  description = "Market options, e.g. { market_type = \"spot\" } for a spot instance. A single node cluster is gone when the spot instance is reclaimed."
  default     = null
}

variable "disable_api_termination" {
  type        = bool
  description = "Enable termination protection."
  default     = null
}

variable "disable_api_stop" {
  type        = bool
  description = "Enable stop protection."
  default     = null
}

variable "user_data_replace_on_change" {
  type        = bool
  description = "Replace the instance when the generated user data changes. When false a change stops / starts the instance and has no other effect, see the README."
  default     = false
}

variable "data_volume" {
  type = object({
    enabled        = optional(bool, false)
    size           = optional(number, 50)
    type           = optional(string, "gp3")
    iops           = optional(number)
    throughput     = optional(number)
    encrypted      = optional(bool, true)
    kms_key_id     = optional(string)
    snapshot_id    = optional(string)
    final_snapshot = optional(bool, false)
    device_name    = optional(string, "/dev/sdf")
    mount_point    = optional(string, "/var/lib/rancher/k3s/storage")
    tags           = optional(map(string), {})
  })
  description = <<-EOT
    Dedicated EBS volume for the persistent volumes of the k3s local-path storage class (the default storage class). Disabled by default.
    The volume is created in the availability zone of subnet_id, formatted (ext4) at first boot if it has no filesystem, mounted at
    mount_point and set as the local-path storage directory (--default-local-storage-path). It is a separate resource, so it survives a
    replacement of the instance and is re-attached to the new one (its data is kept, the PV objects of the old cluster are not).
    final_snapshot takes a snapshot when the volume is destroyed.
  EOT
  default     = {}

  validation {
    condition     = startswith(var.data_volume.mount_point, "/") && var.data_volume.mount_point != "/"
    error_message = "data_volume.mount_point must be an absolute path other than /."
  }

  validation {
    condition     = can(regex("^/dev/(sd[f-p]|xvd[f-p])$", var.data_volume.device_name))
    error_message = "data_volume.device_name must be one of /dev/sdf - /dev/sdp (or /dev/xvdf - /dev/xvdp)."
  }

  validation {
    condition     = var.data_volume.size == null || var.data_volume.size >= 1
    error_message = "data_volume.size must be at least 1 (GiB)."
  }
}

###############################################################################
# IAM
###############################################################################
variable "create_iam_instance_profile" {
  type        = bool
  description = "Create an IAM role and instance profile (with the SSM policy when ssm_enabled). Set to false to use iam_instance_profile."
  default     = true
}

variable "iam_instance_profile" {
  type        = string
  description = "Existing instance profile, used when create_iam_instance_profile is false."
  default     = null
}

variable "iam_role_name" {
  type        = string
  description = "Name prefix of the created IAM role. Defaults to the value of name."
  default     = null
}

variable "iam_role_permissions_boundary" {
  type        = string
  description = "ARN of the permissions boundary of the created IAM role."
  default     = null
}

variable "ssm_enabled" {
  type        = bool
  description = "Attach AmazonSSMManagedInstanceCore to the created role, for Session Manager shell and port forwarding (the Ubuntu AMIs ship the agent)."
  default     = true
}

variable "iam_role_policies" {
  type        = map(string)
  description = "Additional policies (name => ARN) attached to the created IAM role."
  default     = {}
}

###############################################################################
# Security group
###############################################################################
variable "create_security_group" {
  type        = bool
  description = "Create a security group from security_group_ingress_rules / security_group_egress_rules. Set to false to rely on vpc_security_group_ids only."
  default     = true
}

variable "security_group_name" {
  type        = string
  description = "Name prefix of the created security group. Defaults to the value of name."
  default     = null
}

variable "security_group_ingress_rules" {
  type = map(object({
    cidr_ipv4                    = optional(string)
    cidr_ipv6                    = optional(string)
    description                  = optional(string)
    from_port                    = optional(number)
    ip_protocol                  = optional(string, "tcp")
    prefix_list_id               = optional(string)
    referenced_security_group_id = optional(string)
    tags                         = optional(map(string), {})
    to_port                      = optional(number)
  }))
  description = "Ingress rules of the created security group, one source each. The default opens ssh, http and https to the whole internet: restrict ssh (or drop it and use SSM) for anything but a lab."
  default = {
    ssh_ipv4   = { description = "ssh", from_port = 22, to_port = 22, cidr_ipv4 = "0.0.0.0/0" }
    ssh_ipv6   = { description = "ssh", from_port = 22, to_port = 22, cidr_ipv6 = "::/0" }
    http_ipv4  = { description = "http", from_port = 80, to_port = 80, cidr_ipv4 = "0.0.0.0/0" }
    http_ipv6  = { description = "http", from_port = 80, to_port = 80, cidr_ipv6 = "::/0" }
    https_ipv4 = { description = "https", from_port = 443, to_port = 443, cidr_ipv4 = "0.0.0.0/0" }
    https_ipv6 = { description = "https", from_port = 443, to_port = 443, cidr_ipv6 = "::/0" }
  }
}

variable "security_group_egress_rules" {
  type = map(object({
    cidr_ipv4                    = optional(string)
    cidr_ipv6                    = optional(string)
    description                  = optional(string)
    from_port                    = optional(number)
    ip_protocol                  = optional(string, "tcp")
    prefix_list_id               = optional(string)
    referenced_security_group_id = optional(string)
    tags                         = optional(map(string), {})
    to_port                      = optional(number)
  }))
  description = "Egress rules of the created security group. k3s needs outbound https (get.k3s.io, github releases, container registries, helm repos)."
  default = {
    ipv4_default = { cidr_ipv4 = "0.0.0.0/0", description = "Allow all IPv4 traffic", ip_protocol = "-1" }
    ipv6_default = { cidr_ipv6 = "::/0", description = "Allow all IPv6 traffic", ip_protocol = "-1" }
  }
}

###############################################################################
# k3s
###############################################################################
variable "k3s_channel" {
  type        = string
  description = "k3s release channel (stable, latest, v1.xx). Ignored when k3s_version is set."
  default     = "stable"
}

variable "k3s_version" {
  type        = string
  description = "Pin an exact k3s version (e.g. v1.36.5+k3s1). Takes precedence over k3s_channel."
  default     = null
}

variable "k3s_extra_args" {
  type        = list(string)
  description = "Extra args for the k3s server, e.g. [\"--disable=traefik\"]."
  default     = []
}

variable "k3s_tls_san" {
  type        = list(string)
  description = "Additional names / IPs added to the k3s api certificate. The public IPv4 (auto-assigned or Elastic IP) is added by the module."
  default     = []
}

variable "containerd_disable_apparmor" {
  type        = bool
  description = "Run containers without the containerd AppArmor profile. Needed on Ubuntu 26.04 (AppArmor 5), where the profile blocks containers from signalling themselves (vmagent / vmalert crash on reload). Written to the containerd config-v3.toml.d drop-in dir, so k3s >= 1.31."
  default     = false
}

variable "ssh_user" {
  type        = string
  description = "Login user of the AMI, used in kubeconfig_command (ubuntu for the Canonical images)."
  default     = "ubuntu"
}

###############################################################################
# Argo CD
###############################################################################
variable "argocd" {
  type = object({
    enabled       = optional(bool, true)
    namespace     = optional(string, "argocd")
    release_name  = optional(string, "argocd")
    chart_repo    = optional(string, "https://argoproj.github.io/argo-helm")
    chart_name    = optional(string, "argo-cd")
    chart_version = optional(string, "10.10.5")
    values        = optional(string, "")
    timeout       = optional(string, "10m")
    apps = optional(object({
      release_name  = optional(string, "argocd-apps")
      chart_repo    = optional(string, "https://argoproj.github.io/argo-helm")
      chart_name    = optional(string, "argocd-apps")
      chart_version = optional(string, "2.0.7")
      values        = optional(string, "")
      timeout       = optional(string, "10m")
    }))
    app_of_apps = optional(object({
      name                = optional(string, "apps")
      project             = optional(string, "cluster-addons")
      repo_url            = string
      target_revision     = optional(string, "HEAD")
      path                = optional(string, ".")
      value_files         = optional(list(string), [])
      automated_prune     = optional(bool, false)
      automated_self_heal = optional(bool, true)
    }))
  })
  description = <<-EOT
    Argo CD installed by the k3s helm controller at first boot (a HelmChart manifest dropped into the k3s auto-deploy directory).
    values is a yaml string passed to the chart, e.g. yamlencode({ configs = { params = { "server.insecure" = true } } }).
    apps installs the argocd-apps chart (Applications, AppProjects, ApplicationSets) into the same namespace once the Argo CD CRDs exist; null (default) skips it.
    Its values is a yaml string with applications / projects / applicationsets, see https://github.com/argoproj/argo-helm/tree/main/charts/argocd-apps.
    app_of_apps adds a root Application that points at a git path (a directory of manifests, or helm value_files), plus an AppProject named project
    (created unless it is "default"). It is merged into the argocd-apps values, so it enables the chart on its own and can be combined with apps.values.
    Private repos need argocd_repo_credentials.
    Changing any of it later has no effect on an existing instance, see the README.
  EOT
  default     = {}

  validation {
    condition     = (var.argocd.apps == null && var.argocd.app_of_apps == null) || var.argocd.enabled
    error_message = "argocd.apps and argocd.app_of_apps require argocd.enabled = true."
  }
}

variable "argocd_repo_credentials" {
  type = map(object({
    type                       = optional(string, "deploy_key")
    url                        = string
    ssh_private_key            = optional(string)
    github_app_id              = optional(string)
    github_app_installation_id = optional(string)
    github_app_private_key     = optional(string)
    username                   = optional(string)
    password                   = optional(string)
    secret_ssm_parameter       = optional(string)
    secret_kms_key_arn         = optional(string)
  }))
  description = <<-EOT
    Git repository credentials for Argo CD, keyed by the name of the Kubernetes secret (label argocd.argoproj.io/secret-type=repo-creds).
    A credential applies to every repo whose url starts with url, e.g. "https://github.com/my-org" covers the whole organization.
    type is one of:
      deploy_key - ssh_private_key (use an ssh url such as git@github.com:my-org/repo.git)
      github_app - github_app_id, github_app_installation_id, github_app_private_key (https url)
      https      - username, password (a personal access token)
    secret_ssm_parameter is the name (or ARN) of an SSM parameter (SecureString) that holds the secret part instead: ssh_private_key for
    deploy_key, github_app_private_key for github_app, password for https. It takes precedence over the inline field. The instance reads it
    at boot with its IAM role, so the secret never enters the Terraform state or the user data. The created role is granted ssm:GetParameter
    on exactly these parameters; with create_iam_instance_profile = false grant it to your instance profile yourself. secret_kms_key_arn is
    the customer managed KMS key of the parameter (kms:Decrypt is granted through SSM); leave it null for the default aws/ssm key.
    Inline secrets are written into the instance user data, readable by root on the instance, through the metadata service and by IAM
    principals allowed ec2:DescribeInstanceAttribute. Use read-only credentials. Changing them later has no effect on an existing instance,
    see the README.
  EOT
  default     = {}
  sensitive   = true

  validation {
    condition     = length(var.argocd_repo_credentials) == 0 || var.argocd.enabled
    error_message = "argocd_repo_credentials requires argocd.enabled = true."
  }

  validation {
    condition     = alltrue([for c in values(var.argocd_repo_credentials) : contains(["deploy_key", "github_app", "https"], c.type)])
    error_message = "type must be one of deploy_key, github_app, https."
  }

  validation {
    condition = alltrue([
      for c in values(var.argocd_repo_credentials) :
      c.type == "deploy_key" ? (c.ssh_private_key != null || c.secret_ssm_parameter != null) :
      c.type == "github_app" ? (c.github_app_id != null && c.github_app_installation_id != null && (c.github_app_private_key != null || c.secret_ssm_parameter != null)) :
      (c.username != null && (c.password != null || c.secret_ssm_parameter != null))
    ])
    error_message = "Missing fields: deploy_key needs ssh_private_key, github_app needs github_app_id, github_app_installation_id and github_app_private_key, https needs username and password. The secret part (key / password) can come from secret_ssm_parameter instead."
  }

  validation {
    condition     = alltrue([for c in values(var.argocd_repo_credentials) : c.secret_kms_key_arn == null || c.secret_ssm_parameter != null])
    error_message = "secret_kms_key_arn is only used together with secret_ssm_parameter."
  }
}

###############################################################################
# WireGuard
###############################################################################
variable "wireguard" {
  type = object({
    enabled             = optional(bool, false)
    interface           = optional(string, "wg0")
    listen_port         = optional(number, 51820)
    config_template     = optional(string)
    private_key_file    = optional(string)
    secret_files        = optional(map(string), {})
    template_vars       = optional(map(string), {})
    ip_forward          = optional(bool, false)
    open_security_group = optional(bool, true)
    source_cidrs        = optional(list(string), ["0.0.0.0/0", "::/0"])
  })
  description = <<-EOT
    WireGuard installed on the instance through cloud-init (the wireguard package, /etc/wireguard/<interface>.conf, wg-quick@<interface>). Disabled by default.
    config_template is the path of the raw WireGuard config, rendered with templatefile(). Available template variables:
      private_key  - content of private_key_file (read by the module, never passed through a variable)
      listen_port, interface
      one variable per entry of secret_files (name => file path, e.g. a PresharedKey) and per entry of template_vars (name => plain value)
    Paths are relative to the directory Terraform runs in, use "$${path.module}/..." in the caller. A literal "$${" in the config has to be written "$$$${".
    ip_forward turns on ipv4/ipv6 forwarding (needed when the instance routes traffic for the peers).
    open_security_group adds an inbound udp rule for listen_port to the created security group, one per entry of source_cidrs. It has no effect with
    create_security_group = false: open the port in your own security group.
    Changing any of it later has no effect on an existing instance, see the README.
  EOT
  default     = {}

  validation {
    condition     = !var.wireguard.enabled || (var.wireguard.config_template != null && var.wireguard.private_key_file != null)
    error_message = "wireguard.config_template and wireguard.private_key_file are required when wireguard.enabled is true."
  }

  validation {
    condition = !var.wireguard.enabled || (
      var.wireguard.config_template != null && var.wireguard.private_key_file != null &&
      alltrue([for f in concat([var.wireguard.config_template, var.wireguard.private_key_file], values(var.wireguard.secret_files)) : fileexists(f)])
    )
    error_message = "A file referenced by wireguard (config_template, private_key_file or secret_files) does not exist."
  }

  validation {
    condition     = can(regex("^[a-zA-Z0-9_=+.-]{1,15}$", var.wireguard.interface))
    error_message = "wireguard.interface must be 1-15 characters of [a-zA-Z0-9_=+.-]."
  }

  validation {
    condition     = var.wireguard.listen_port >= 1 && var.wireguard.listen_port <= 65535
    error_message = "wireguard.listen_port must be between 1 and 65535."
  }

  validation {
    condition     = !contains(keys(var.wireguard.secret_files), "private_key") && !contains(keys(var.wireguard.secret_files), "listen_port") && !contains(keys(var.wireguard.secret_files), "interface")
    error_message = "wireguard.secret_files must not use the reserved names private_key, listen_port or interface."
  }
}
