data "aws_partition" "current" {}

data "aws_region" "current" {
  region = var.region
}

# The AMI architecture follows the instance type (t4g / m7g / c8g ... are arm64).
data "aws_ec2_instance_type" "this" {
  region        = var.region
  instance_type = var.instance_type
}

locals {
  region = data.aws_region.current.region
  arch   = contains(data.aws_ec2_instance_type.this.supported_architectures, "arm64") ? "arm64" : "amd64"

  # Canonical publishes the current Ubuntu AMI per release / arch in public SSM parameters.
  ami_ssm_parameter = coalesce(
    var.ami_ssm_parameter,
    "/aws/service/canonical/ubuntu/server/${var.ubuntu_release}/stable/current/${local.arch}/hvm/ebs-gp3/ami-id",
  )

  # k3s install script, run by cloud-init. The public IPv4 of an instance is NATed by AWS, so it is not on the nic and k3s does not
  # add it to the api certificate by itself. The Elastic IP (when created) is known before the instance and goes in directly; the
  # auto-assigned public IPv4 is read from the instance metadata service (IMDSv2) at boot (skipped if there is none).
  k3s_install_version = var.k3s_version != null ? "INSTALL_K3S_VERSION='${var.k3s_version}'" : "INSTALL_K3S_CHANNEL='${var.k3s_channel}'"
  k3s_args = concat(
    ["$${IPV4:+--tls-san=$IPV4}"],
    var.create_eip ? ["--tls-san=${aws_eip.this[0].public_ip}"] : [],
    [for san in var.k3s_tls_san : "--tls-san=${san}"],
    local.dv_enabled ? ["--default-local-storage-path=${var.data_volume.mount_point}"] : [],
    var.k3s_extra_args,
  )
  imds = "http://169.254.169.254/latest"
  k3s_install = join("; ", [
    "TOKEN=$(curl -fs --retry 5 --retry-connrefused -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 300' ${local.imds}/api/token || true)",
    "IPV4=$(curl -fs --retry 5 --retry-connrefused -H \"X-aws-ec2-metadata-token: $TOKEN\" ${local.imds}/meta-data/public-ipv4 || true)",
    # retried: with an Elastic IP and no auto-assigned public IP the instance has no internet access until the EIP is associated
    "curl -sfL --retry 30 --retry-delay 5 --retry-all-errors https://get.k3s.io | ${local.k3s_install_version} sh -s - server ${join(" ", local.k3s_args)}",
  ])

  # Data volume for the local-path storage class. On Nitro instances an EBS volume shows up as an NVMe device whose serial is the volume
  # id without the dash (udev links it under /dev/disk/by-id); the requested device name is not visible to the OS there. Xen instances
  # (t2, m4 ...) expose it under the device name with sd -> xvd. The volume is attached after the instance starts, so the script waits.
  # It only formats a device without a filesystem: a volume re-attached to a replacement instance keeps its data.
  dv_enabled     = var.data_volume.enabled
  dv_script_path = "/usr/local/sbin/k3s-data-volume.sh"
  # the fstab entry is nofail (a missing volume must not block the boot), so k3s itself requires the mount: without it k3s does not start
  # instead of silently writing PVC data into the empty directory on the root volume
  dv_k3s_dropin = "[Unit]\nRequiresMountsFor=${var.data_volume.mount_point}\n"
  dv_script = local.dv_enabled ? join("\n", [
    "#!/bin/sh",
    "set -eu",
    "NVME=/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_${replace(aws_ebs_volume.data[0].id, "-", "")}",
    "XEN=${replace(var.data_volume.device_name, "/dev/sd", "/dev/xvd")}",
    "MNT=${var.data_volume.mount_point}",
    "i=0",
    "while :; do",
    "  if [ -e \"$NVME\" ]; then DEV=$(readlink -f \"$NVME\"); break; fi",
    "  if [ -b \"$XEN\" ]; then DEV=$XEN; break; fi",
    "  i=$((i + 1)); if [ \"$i\" -gt 120 ]; then echo \"data volume ${aws_ebs_volume.data[0].id} not attached after 10 minutes\" >&2; exit 1; fi",
    "  sleep 5",
    "done",
    "blkid \"$DEV\" >/dev/null 2>&1 || mkfs.ext4 -q -L k3s-data \"$DEV\"",
    "UUID=$(blkid -s UUID -o value \"$DEV\")",
    "mkdir -p \"$MNT\"",
    "grep -q \"^UUID=$UUID \" /etc/fstab || echo \"UUID=$UUID $MNT ext4 defaults,nofail,x-systemd.device-timeout=30s 0 2\" >> /etc/fstab",
    "mountpoint -q \"$MNT\" || mount \"$MNT\"",
    "",
  ]) : ""

  # The k3s helm controller installs every HelmChart found in the auto-deploy directory once the api is up.
  argocd_manifest = {
    apiVersion = "helm.cattle.io/v1"
    kind       = "HelmChart"
    metadata = {
      name      = var.argocd.release_name
      namespace = "kube-system"
    }
    spec = merge(
      {
        repo            = var.argocd.chart_repo
        chart           = var.argocd.chart_name
        version         = var.argocd.chart_version
        targetNamespace = var.argocd.namespace
        createNamespace = true
        timeout         = var.argocd.timeout
      },
      var.argocd.values != "" ? { valuesContent = var.argocd.values } : {},
    )
  }

  # argocd-apps creates Application / AppProject objects, so it must wait for the CRDs of the argo-cd chart. Its manifest is
  # written outside the auto-deploy directory and moved in by a one-shot unit once the CRDs are established.
  apps_enabled     = var.argocd.enabled && (var.argocd.apps != null || var.argocd.app_of_apps != null)
  apps_staging     = "/var/lib/argocd-bootstrap/${local.apps_release_name}.yaml"
  apps_target      = "/var/lib/rancher/k3s/server/manifests/${local.apps_release_name}.yaml"
  apps_script_path = "/usr/local/sbin/argocd-apps-bootstrap.sh"
  apps_script      = <<-EOT
    #!/bin/sh
    # wait (up to 1h) for the Argo CD CRDs, then hand the argocd-apps HelmChart over to the k3s helm controller
    i=0
    while [ "$i" -lt 360 ]; do
      if k3s kubectl get crd applications.argoproj.io appprojects.argoproj.io >/dev/null 2>&1 &&
        k3s kubectl wait --for=condition=established --timeout=120s crd/applications.argoproj.io crd/appprojects.argoproj.io >/dev/null 2>&1; then
        exec mv ${local.apps_staging} ${local.apps_target}
      fi
      i=$((i + 1))
      sleep 10
    done
    echo "argo cd crds did not show up, ${local.apps_staging} was not applied" >&2
    exit 1
  EOT

  # Root Application (and its AppProject) merged into the argocd-apps values next to whatever the caller passed in apps.values.
  # The project is open on purpose, like the one aws-eks creates: it is for cluster addons managed by the root app.
  aoa                = var.argocd.app_of_apps
  apps_user_values   = yamldecode(var.argocd.apps != null && trimspace(var.argocd.apps.values) != "" ? var.argocd.apps.values : "{}")
  apps_release_name  = var.argocd.apps != null ? var.argocd.apps.release_name : "argocd-apps"
  apps_chart_repo    = var.argocd.apps != null ? var.argocd.apps.chart_repo : "https://argoproj.github.io/argo-helm"
  apps_chart_name    = var.argocd.apps != null ? var.argocd.apps.chart_name : "argocd-apps"
  apps_chart_version = var.argocd.apps != null ? var.argocd.apps.chart_version : "2.0.7"
  apps_timeout       = var.argocd.apps != null ? var.argocd.apps.timeout : "10m"
  apps_values = local.aoa == null ? (var.argocd.apps != null ? var.argocd.apps.values : "") : yamlencode(merge(local.apps_user_values, {
    projects = merge(
      try(local.apps_user_values.projects, {}),
      local.aoa.project == "default" ? {} : {
        (local.aoa.project) = {
          namespace                = var.argocd.namespace
          additionalLabels         = { "app.kubernetes.io/managed-by" = "terraform" }
          finalizers               = ["resources-finalizer.argocd.argoproj.io"]
          description              = "Cluster addons"
          sourceRepos              = ["*"]
          destinations             = [{ namespace = "*", server = "https://kubernetes.default.svc" }]
          clusterResourceWhitelist = [{ group = "*", kind = "*" }]
        }
      },
    )
    applications = merge(
      try(local.apps_user_values.applications, {}),
      {
        (local.aoa.name) = {
          namespace        = var.argocd.namespace
          additionalLabels = { "app.kubernetes.io/managed-by" = "terraform" }
          finalizers       = ["resources-finalizer.argocd.argoproj.io"]
          project          = local.aoa.project
          source = merge(
            {
              repoURL        = local.aoa.repo_url
              targetRevision = local.aoa.target_revision
              path           = local.aoa.path
            },
            length(local.aoa.value_files) > 0 ? { helm = { valueFiles = local.aoa.value_files } } : {},
            length(local.aoa.value_files) == 0 ? { directory = { recurse = true } } : {},
          )
          destination = { server = "https://kubernetes.default.svc", namespace = var.argocd.namespace }
          syncPolicy = {
            automated   = { prune = local.aoa.automated_prune, selfHeal = local.aoa.automated_self_heal }
            syncOptions = ["ApplyOutOfSyncOnly=true"]
          }
        }
      },
    )
  }))

  # inline secrets go into a manifest file; SSM ones are read by the instance at boot and never reach state or user data
  repo_creds_inline = { for name, c in var.argocd_repo_credentials : name => c if c.secret_ssm_parameter == null }
  repo_creds_ssm = nonsensitive({ for name, c in var.argocd_repo_credentials : name => {
    parameter    = c.secret_ssm_parameter
    kms_key_arn  = c.secret_kms_key_arn
    secret_field = c.type == "deploy_key" ? "sshPrivateKey" : c.type == "github_app" ? "githubAppPrivateKey" : "password"
    fields = merge(
      { type = "git", url = c.url },
      c.type == "github_app" ? { githubAppID = c.github_app_id, githubAppInstallationID = c.github_app_installation_id } : {},
      c.type == "https" ? { username = c.username } : {},
    )
  } if c.secret_ssm_parameter != null })
  repo_creds_enabled     = var.argocd.enabled && nonsensitive(length(local.repo_creds_inline) > 0)
  repo_creds_ssm_enabled = var.argocd.enabled && length(local.repo_creds_ssm) > 0
  repo_creds_secret = { for name, c in local.repo_creds_inline : name => (
    c.type == "deploy_key" ? c.ssh_private_key : c.type == "github_app" ? c.github_app_private_key : c.password
  ) }
  repo_creds_secrets = [for name, c in local.repo_creds_inline : {
    apiVersion = "v1"
    kind       = "Secret"
    metadata = {
      name      = name
      namespace = var.argocd.namespace
      labels    = { "argocd.argoproj.io/secret-type" = "repo-creds" }
    }
    type = "Opaque"
    stringData = merge(
      { type = "git", url = c.url },
      c.type == "deploy_key" ? { sshPrivateKey = local.repo_creds_secret[name] } : {},
      c.type == "github_app" ? { githubAppID = c.github_app_id, githubAppInstallationID = c.github_app_installation_id, githubAppPrivateKey = local.repo_creds_secret[name] } : {},
      c.type == "https" ? { username = c.username, password = local.repo_creds_secret[name] } : {},
    )
  }]
  repo_creds_manifest = join("---\n", [for m in concat(
    [{ apiVersion = "v1", kind = "Namespace", metadata = { name = var.argocd.namespace } }],
    local.repo_creds_secrets,
  ) : yamlencode(m)])

  repo_creds_ssm_spec_path   = "/etc/argocd-repo-creds.json"
  repo_creds_ssm_script_path = "/usr/local/sbin/argocd-repo-creds.py"
  repo_creds_ssm_spec = jsonencode({
    namespace   = var.argocd.namespace
    region      = local.region
    dns_suffix  = data.aws_partition.current.dns_suffix
    credentials = { for name, c in local.repo_creds_ssm : name => { parameter = c.parameter, secret_field = c.secret_field, fields = c.fields } }
  })
  # a parameter is given by name (with or without the leading slash) or by its full ARN
  repo_creds_ssm_parameter_arns = [for c in values(local.repo_creds_ssm) : startswith(c.parameter, "arn:") ? c.parameter :
  "arn:${data.aws_partition.current.partition}:ssm:${local.region}:${data.aws_caller_identity.current.account_id}:parameter/${trimprefix(c.parameter, "/")}"]
  repo_creds_ssm_kms_key_arns = distinct(compact([for c in values(local.repo_creds_ssm) : c.kms_key_arn]))

  argocd_apps_manifest = local.apps_enabled ? {
    apiVersion = "helm.cattle.io/v1"
    kind       = "HelmChart"
    metadata = {
      name      = local.apps_release_name
      namespace = "kube-system"
    }
    spec = merge(
      {
        repo            = local.apps_chart_repo
        chart           = local.apps_chart_name
        version         = local.apps_chart_version
        targetNamespace = var.argocd.namespace
        timeout         = local.apps_timeout
      },
      local.apps_values != "" ? { valuesContent = local.apps_values } : {},
    )
  } : null

  # chart fullname: the release name when it already contains "argocd", else <release>-argocd
  argocd_fullname = strcontains(var.argocd.release_name, "argocd") ? var.argocd.release_name : "${var.argocd.release_name}-argocd"

  # WireGuard: the config is a user supplied template, the secrets are read from files here so they never travel through a variable.
  # sensitive() marks them, which makes the rendered config and with it the whole user data sensitive.
  wg_enabled = var.wireguard.enabled
  wg_secrets = { for name, path in(local.wg_enabled ? merge(var.wireguard.secret_files, { private_key = var.wireguard.private_key_file }) : {}) :
  name => sensitive(trimspace(file(path))) }
  wg_config = local.wg_enabled ? templatefile(var.wireguard.config_template, merge(
    var.wireguard.template_vars,
    local.wg_secrets,
    { listen_port = var.wireguard.listen_port, interface = var.wireguard.interface },
  )) : ""
  # security group rules hold a single cidr each: one rule per source, ipv4 or ipv6 depending on the address
  wg_ingress_rules = local.wg_enabled && var.wireguard.open_security_group ? {
    for i, cidr in var.wireguard.source_cidrs : "wireguard-${i}" => {
      description = "wireguard"
      ip_protocol = "udp"
      from_port   = var.wireguard.listen_port
      to_port     = var.wireguard.listen_port
      cidr_ipv4   = strcontains(cidr, ":") ? null : cidr
      cidr_ipv6   = strcontains(cidr, ":") ? cidr : null
    }
  } : {}

  cloud_config = merge({
    package_update = true
    write_files = concat(
      var.argocd.enabled ? [{
        path        = "/var/lib/rancher/k3s/server/manifests/${var.argocd.release_name}.yaml"
        owner       = "root:root"
        permissions = "0600"
        content     = yamlencode(local.argocd_manifest)
      }] : [],
      local.repo_creds_enabled ? [{
        path        = "/var/lib/rancher/k3s/server/manifests/argocd-repo-creds.yaml"
        owner       = "root:root"
        permissions = "0600"
        content     = local.repo_creds_manifest
      }] : [],
      local.wg_enabled ? [{
        path        = "/etc/wireguard/${var.wireguard.interface}.conf"
        owner       = "root:root"
        permissions = "0600"
        content     = local.wg_config
      }] : [],
      local.wg_enabled && var.wireguard.ip_forward ? [{
        path        = "/etc/sysctl.d/99-wireguard.conf"
        owner       = "root:root"
        permissions = "0644"
        content     = "net.ipv4.ip_forward = 1\nnet.ipv6.conf.all.forwarding = 1\n"
      }] : [],
      var.containerd_disable_apparmor ? [{
        path        = "/var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d/10-disable-apparmor.toml"
        owner       = "root:root"
        permissions = "0644"
        content     = "version = 3\n\n[plugins.'io.containerd.cri.v1.runtime']\n  disable_apparmor = true\n"
      }] : [],
      local.dv_enabled ? [
        {
          path        = local.dv_script_path
          owner       = "root:root"
          permissions = "0700"
          content     = local.dv_script
        },
        {
          # written before the install script creates k3s.service, picked up by its daemon-reload
          path        = "/etc/systemd/system/k3s.service.d/data-volume.conf"
          owner       = "root:root"
          permissions = "0644"
          content     = local.dv_k3s_dropin
        },
      ] : [],
      local.apps_enabled ? [
        {
          path        = local.apps_staging
          owner       = "root:root"
          permissions = "0600"
          content     = yamlencode(local.argocd_apps_manifest)
        },
        {
          path        = local.apps_script_path
          owner       = "root:root"
          permissions = "0700"
          content     = local.apps_script
        },
      ] : [],
      local.repo_creds_ssm_enabled ? [
        {
          # parameter names only, no secret values
          path        = local.repo_creds_ssm_spec_path
          owner       = "root:root"
          permissions = "0600"
          content     = local.repo_creds_ssm_spec
        },
        {
          path        = local.repo_creds_ssm_script_path
          owner       = "root:root"
          permissions = "0700"
          content     = file("${path.module}/files/argocd-repo-creds.py")
        },
      ] : [],
    )
    runcmd = concat(
      local.wg_enabled && var.wireguard.ip_forward ? ["sysctl --system"] : [],
      local.wg_enabled ? ["systemctl enable --now wg-quick@${var.wireguard.interface}"] : [],
      # k3s is not installed without its data volume, PVCs would silently end up on the root volume
      local.dv_enabled ? ["${local.dv_script_path} || { echo 'data volume setup failed, k3s not installed' >&2; exit 1; }"] : [],
      [local.k3s_install],
      local.apps_enabled ? ["systemd-run --unit=argocd-apps-bootstrap --no-block ${local.apps_script_path}"] : [],
      local.repo_creds_ssm_enabled ? ["systemd-run --unit=argocd-repo-creds --no-block ${local.repo_creds_ssm_script_path}"] : [],
    )
  }, local.wg_enabled ? { packages = ["wireguard"] } : {})

  user_data = "#cloud-config\n${yamlencode(local.cloud_config)}"
  # gzip keeps large Argo CD values under the 16 KB EC2 limit, cloud-init detects and unpacks it
  user_data_base64 = base64gzip(local.user_data)

  key_name = var.create_key_pair ? aws_key_pair.this[0].key_name : var.key_name

  iam_role_policies = merge(
    var.ssm_enabled ? { AmazonSSMManagedInstanceCore = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore" } : {},
    var.iam_role_policies,
  )
}

################################################################################
# Argo CD repo credentials from SSM, read by the instance role at boot
################################################################################

data "aws_caller_identity" "current" {}

resource "aws_iam_role_policy" "repo_creds" {
  count = var.create_iam_instance_profile && local.repo_creds_ssm_enabled ? 1 : 0

  name = "argocd-repo-creds-ssm"
  role = module.ec2_instance.iam_role_name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Sid      = "ReadRepoCredentials"
        Effect   = "Allow"
        Action   = "ssm:GetParameter"
        Resource = local.repo_creds_ssm_parameter_arns
      }],
      # aws/ssm needs no statement, only customer keys
      length(local.repo_creds_ssm_kms_key_arns) > 0 ? [{
        Sid       = "DecryptRepoCredentials"
        Effect    = "Allow"
        Action    = "kms:Decrypt"
        Resource  = local.repo_creds_ssm_kms_key_arns
        Condition = { StringEquals = { "kms:ViaService" = "ssm.${local.region}.${data.aws_partition.current.dns_suffix}" } }
      }] : [],
    )
  })
}

################################################################################
# Key pair
################################################################################

resource "aws_key_pair" "this" {
  count = var.create_key_pair ? 1 : 0

  region = var.region

  key_name   = coalesce(var.key_pair_name, var.name)
  public_key = var.ssh_public_key

  tags = var.tags
}

################################################################################
# Elastic IP
# Created here and not by the instance module: its address has to be known before the instance boots, to go into the api certificate.
################################################################################

resource "aws_eip" "this" {
  count = var.create_eip ? 1 : 0

  region = var.region

  domain = "vpc"

  tags = merge(var.tags, { Name = var.name })
}

resource "aws_eip_association" "this" {
  count = var.create_eip ? 1 : 0

  region = var.region

  instance_id   = module.ec2_instance.id
  allocation_id = aws_eip.this[0].id
}

################################################################################
# Data volume
# Created here and not through ebs_volumes of the instance module: its id has to be known before the instance boots (the device is
# found by it), and it must not depend on the instance so that it survives a replacement.
################################################################################

data "aws_subnet" "this" {
  count = local.dv_enabled ? 1 : 0

  region = var.region

  id = var.subnet_id
}

resource "aws_ebs_volume" "data" {
  #checkov:skip=CKV_AWS_3:encrypted by default (data_volume.encrypted = true), the static check cannot resolve the variable
  count = local.dv_enabled ? 1 : 0

  region = var.region

  availability_zone = data.aws_subnet.this[0].availability_zone
  size              = var.data_volume.size
  type              = var.data_volume.type
  iops              = var.data_volume.iops
  throughput        = var.data_volume.throughput
  encrypted         = var.data_volume.encrypted
  kms_key_id        = var.data_volume.kms_key_id
  snapshot_id       = var.data_volume.snapshot_id
  final_snapshot    = var.data_volume.final_snapshot

  tags = merge(var.tags, var.data_volume.tags, { Name = "${var.name}-data" })
}

resource "aws_volume_attachment" "data" {
  count = local.dv_enabled ? 1 : 0

  region = var.region

  device_name = var.data_volume.device_name
  volume_id   = aws_ebs_volume.data[0].id
  instance_id = module.ec2_instance.id

  # a clean unmount before detach when the instance is replaced or the volume is removed
  stop_instance_before_detaching = true
}

################################################################################
# Instance
################################################################################

module "ec2_instance" {
  source = "git::https://github.com/terraform-aws-modules/terraform-aws-ec2-instance.git?ref=294fb8928bc0f7e0d9ba5bea41a8236c9a7a95d9" # v6.4.1

  name          = var.name
  region        = var.region
  tags          = var.tags
  instance_tags = var.instance_tags

  ami                = var.ami
  ami_ssm_parameter  = local.ami_ssm_parameter
  ignore_ami_changes = var.ignore_ami_changes
  instance_type      = var.instance_type
  key_name           = local.key_name

  subnet_id                   = var.subnet_id
  private_ip                  = var.private_ip
  associate_public_ip_address = var.associate_public_ip_address
  ipv6_address_count          = var.ipv6_address_count
  vpc_security_group_ids      = var.vpc_security_group_ids
  placement_group             = var.placement_group

  root_block_device       = var.root_block_device
  ebs_volumes             = var.ebs_volumes
  metadata_options        = var.metadata_options
  monitoring              = var.monitoring
  cpu_credits             = var.cpu_credits
  instance_market_options = var.instance_market_options
  disable_api_termination = var.disable_api_termination
  disable_api_stop        = var.disable_api_stop

  user_data_base64            = local.user_data_base64
  user_data_replace_on_change = var.user_data_replace_on_change

  create_iam_instance_profile   = var.create_iam_instance_profile
  iam_instance_profile          = var.iam_instance_profile
  iam_role_name                 = var.iam_role_name
  iam_role_permissions_boundary = var.iam_role_permissions_boundary
  iam_role_policies             = local.iam_role_policies

  create_security_group        = var.create_security_group
  security_group_name          = var.security_group_name
  security_group_ingress_rules = merge(var.security_group_ingress_rules, local.wg_ingress_rules)
  security_group_egress_rules  = var.security_group_egress_rules
}

# EC2 rejects user data over 16 KB (only a warning here: the api error shows up at apply). It is gzipped, the decoded size is estimated
# from the base64 length. user_data is sensitive when it holds secrets; its length reveals nothing, so just the number is unmarked.
locals {
  user_data_size = nonsensitive(sensitive(floor(length(local.user_data_base64) * 3 / 4)))

  public_ip = var.create_eip ? aws_eip.this[0].public_ip : module.ec2_instance.public_ip
  has_ssh   = var.create_key_pair || var.key_name != null
}

check "user_data_size" {
  assert {
    condition     = local.user_data_size <= 16384
    error_message = "The generated cloud-init is ${local.user_data_size} bytes gzipped, EC2 accepts at most 16384. Trim argocd.values / argocd.apps.values / the wireguard config."
  }
}
