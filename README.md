# aws-ec2-k3s
Single-node [k3s](https://k3s.io) on an AWS EC2 instance, with [Argo CD](https://argo-cd.readthedocs.io) installed at first boot.

Built on [terraform-aws-ec2-instance](https://github.com/terraform-aws-modules/terraform-aws-ec2-instance) (v6.4.1): the instance,
the security group and the IAM role / instance profile are created by it (or reused). This module adds the key pair, an optional
Elastic IP and the cloud-init that installs k3s and Argo CD. It is the AWS counterpart of [hetzner-k3s](https://github.com/iac-module/hetzner-k3s).

## How it works
- **AMI**: the current Canonical Ubuntu image (`ubuntu_release`, default `26.04`) is read from its public SSM parameter. The architecture
  follows `instance_type` (`t4g.medium`, the default, is arm64; `t3.medium` gets the amd64 image). `ignore_ami_changes` is on by default,
  otherwise every new Ubuntu build would replace the instance and the cluster with it. Override with `ami` or `ami_ssm_parameter`.
- **k3s** is installed by cloud-init with the official install script, from `k3s_channel` (default `stable`) or an exact `k3s_version`.
  The public IPv4 of an EC2 instance is NATed by AWS and not on the nic, so k3s does not put it into the api certificate by itself:
  the auto-assigned address is read from the instance metadata service (IMDSv2) at boot, and the Elastic IP (`create_eip`) is known
  before the instance exists and goes in directly. Both end up as `--tls-san`, so `kubectl` works from outside. More names go into `k3s_tls_san`.
- **Argo CD** is installed by the k3s helm controller: cloud-init drops a `HelmChart` manifest into
  `/var/lib/rancher/k3s/server/manifests/` and k3s deploys it as soon as the api is up. No kubeconfig, helm or
  kubernetes provider is needed on the machine that runs Terraform. Pass chart values through `argocd.values` (a yaml string).
  Disable it with `argocd = { enabled = false }`.
- **argocd-apps** ([chart](https://github.com/argoproj/argo-helm/tree/main/charts/argocd-apps)) is optional: set `argocd.apps`
  (`{}` for the defaults) and pass `applications` / `projects` / `applicationsets` as a yaml string in `argocd.apps.values`. It creates
  Argo CD `Application` and `AppProject` objects, so it has to wait for the Argo CD CRDs. Its manifest is therefore staged in
  `/var/lib/argocd-bootstrap/` and a one-shot systemd unit (`argocd-apps-bootstrap`) moves it into the k3s auto-deploy directory once the
  CRDs are established. Progress: `journalctl -u argocd-apps-bootstrap` on the instance.
- **App of apps** (`argocd.app_of_apps`) creates a root `Application` that points at a path of a git repo (a directory of manifests, or
  helm `value_files`) and an `AppProject` for it (`cluster-addons`, created unless `project = "default"`). It is merged into the
  argocd-apps values, so it switches that chart on by itself and can be combined with your own `argocd.apps.values`.
- **Repo credentials** (`argocd_repo_credentials`) are Argo CD `repo-creds` secrets, written next to the Argo CD manifest, so the root
  app can already clone a private repo on the first sync. It is a map keyed by the secret name; a credential applies to every repo whose
  url starts with its `url`. Types: `deploy_key` (ssh private key, ssh url), `github_app` (app id, installation id, private key, https url)
  and `https` (username and token). See [examples/gitops](./examples/gitops). The secret part (ssh key, GitHub App key, password) can
  come from an SSM SecureString instead (`secret_ssm_parameter`, recommended): Terraform only knows the parameter **name**, and the
  instance reads the value **at boot with its IAM role**, so the secret never enters variables, the Terraform state or the user data.
  The created role gets `ssm:GetParameter` on exactly those parameters (plus `kms:Decrypt` through SSM for a customer key in
  `secret_kms_key_arn`). A one-shot systemd unit (`argocd-repo-creds`) waits for the api and the policy, then applies the secrets from
  stdin. Progress: `journalctl -u argocd-repo-creds`. Rotate by updating the parameter and running
  `sudo /usr/local/sbin/argocd-repo-creds.py` on the instance (through SSM). With `create_iam_instance_profile = false` grant
  `ssm:GetParameter` (and `kms:Decrypt`) to your own instance profile.
- **Data volume** (`data_volume`, off by default) is a dedicated EBS volume for the PVCs of the `local-path` storage class (the k3s
  default). It is created in the availability zone of `subnet_id`, found at boot by its volume id, formatted (ext4) only if it has no
  filesystem, mounted at `mount_point` (default `/var/lib/rancher/k3s/storage`) and passed to k3s as `--default-local-storage-path`.
  k3s is not installed when the volume does not show up within 10 minutes, so PVCs never end up on the root volume by accident. After a
  reboot the same holds: a `k3s.service` drop-in (`RequiresMountsFor`) keeps k3s from starting when the volume is not mounted.
- **WireGuard** (`wireguard`, off by default) installs the `wireguard` package, writes `/etc/wireguard/<interface>.conf` (mode 0600) and
  enables `wg-quick@<interface>`. The config is **your own file**, rendered with `templatefile()`, and the private key is read from a
  **separate file** by the module, so it never goes through a variable. See [examples/wireguard](./examples/wireguard).
- **Access**: an EC2 key pair is created from `ssh_public_key` (or reuse `key_name`, or go without ssh). The created IAM role gets
  `AmazonSSMManagedInstanceCore` (`ssm_enabled`), so Session Manager works without ssh or a public IP (the Ubuntu AMIs ship the agent).

## Usage
```hcl
module "k3s" {
  source = "git::https://github.com/iac-module/aws-ec2-k3s.git?ref=v0.0.1"

  name           = "k3s-single"
  subnet_id      = "subnet-0123456789abcdef0" # a public subnet
  create_eip     = true
  ssh_public_key = file("~/.ssh/id_ed25519.pub")
}
```
See [examples](./examples). Auth: the usual AWS provider credentials (`AWS_PROFILE`, environment, SSO, ...).

After `apply`, k3s and Argo CD are ready in 2-4 minutes. The outputs hold ready-to-run commands:

```sh
# kubeconfig over ssh (replaces 127.0.0.1 with the public IPv4)
terraform output -raw kubeconfig_command | sh
export KUBECONFIG=$PWD/k3s.yaml
kubectl get nodes

# initial Argo CD admin password, and the UI on https://localhost:8080
terraform output -raw argocd_admin_password_command | sh
terraform output -raw argocd_port_forward_command | sh
```

Without ssh or a public IP (private subnet, needs the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)):

```sh
terraform output -raw ssm_kubeconfig_command | sh      # copy the yaml between the session banner lines into k3s.yaml
terraform output -raw ssm_api_port_forward_command | sh # keep it running: the kubeconfig points at 127.0.0.1:6443
```

## WireGuard
```hcl
wireguard = {
  enabled          = true
  config_template  = "${path.module}/wg0.conf.tftpl"                # raw wireguard config, a terraform template
  private_key_file = pathexpand("~/.config/wireguard/aws-k3s.key")  # read by the module, kept out of the repo
  template_vars    = { laptop_public_key = "..." }                  # plain values for the template
  ip_forward       = true                                           # when the instance routes the peers' traffic
}
```
The template is plain WireGuard config with placeholders. Available variables: `private_key` (content of `private_key_file`, trimmed),
`listen_port`, `interface`, one per `template_vars` entry and one per `secret_files` entry (`name => file`, for example a `PresharedKey`):

```ini
[Interface]
Address    = 10.8.0.1/24
ListenPort = ${listen_port}
PrivateKey = ${private_key}

[Peer]
PublicKey  = ${laptop_public_key}
AllowedIPs = 10.8.0.2/32
```
- Paths are relative to the directory Terraform runs in (use `${path.module}` in the caller).
- `templatefile()` also interpolates inside comments, and a literal `${` has to be written `$${`.
- The udp `listen_port` is opened in the **created** security group (`open_security_group`, one rule per entry of `source_cidrs`).
  With `create_security_group = false` open it in your own security group.
- The primary nic of Nitro instances is `ens5` (not `eth0`), mind it in `PostUp` / `PostDown` NAT rules. Use `create_eip` so the endpoint
  survives a stop / start.
- Generate the keys outside the repo (`*.key` and `*.pem` are in `.gitignore` as a safety net):

```sh
mkdir -p ~/.config/wireguard; umask 077
wg genkey > ~/.config/wireguard/aws-k3s.key
wg pubkey < ~/.config/wireguard/aws-k3s.key        # server public key, goes into the peers' config
```
- `terraform output wireguard_endpoint` is the `ip:port` for the peer's `Endpoint`. The key is stored in the user data like the other
  secrets (see Notes), so rotating it means a new instance.

## Notes
- **Day-2 changes are not applied** (this includes rotating inline repo credentials; SSM ones see above). cloud-init runs once per instance. Editing `k3s_*`,
  `argocd`, `argocd_repo_credentials` or `wireguard` changes the user data, and EC2 can only update it on a stopped instance: with the
  default `user_data_replace_on_change = false` Terraform **stops and starts the instance** and nothing else happens. Set it to `true` to
  rebuild the instance (and the cluster) instead. Upgrade k3s with its install script and manage Argo CD afterwards in-cluster (edit the
  `HelmChart` in `kube-system`, or let Argo CD manage itself).
- **Secrets and user data.** Everything above is rendered into the instance user data (gzipped). The AWS provider keeps it in the Terraform
  state, so protect the state. It is also readable by root on the instance (`/var/lib/cloud`), through the metadata service, and by any
  IAM principal allowed `ec2:DescribeInstanceAttribute`. The default `metadata_options` (IMDSv2 only, hop limit 1) keeps pods on the
  pod network away from the metadata service, but `hostNetwork` pods still reach it. So: give Argo CD a **read-only** deploy key,
  GitHub App or token, never put other secrets into `argocd.values` / `argocd.apps.values`, and rotate the credential if a workload you
  do not trust runs on the node. `argocd_repo_credentials` and the WireGuard key are sensitive, so they are hidden in plans and outputs.
  Credentials from `secret_ssm_parameter` are the exception: only the parameter name is in the user data and the state. The node role
  can read them, so the same `hostNetwork` caveat applies (keep the hop limit at 1).
- The user data is limited to 16 KB. It is gzipped (cloud-init unpacks it), a `check` warns at plan time when it gets close. The check
  is "known after apply" on the first plan with `create_eip` (the address is not allocated yet).
- **Public IP.** The auto-assigned public IPv4 (`associate_public_ip_address`, or the subnet setting) changes on every stop / start and
  then no longer matches the api certificate: use `create_eip` for anything that lives longer than a lab. With an Elastic IP and no
  auto-assigned address the instance has no internet access until the EIP is associated (a few seconds after launch); the install retries.
- The default `security_group_ingress_rules` open ssh, http and https to the whole internet (the k3s api 6443 is closed). Restrict ssh,
  or drop it and use SSM, and open 6443 only to your address (see [examples/new-resources](./examples/new-resources)).
- k3s ships Traefik as ingress and its ServiceLB binds ports 80 / 443 on the node. Serve the Argo CD UI through it by setting
  `server.insecure` and an ingress in `argocd.values`, or turn Traefik off with `k3s_extra_args = ["--disable=traefik"]`.
- Argo CD needs memory: use an instance with at least 4 GB (`t4g.medium`, the default, has 4 GB). Burstable instances default to
  `unlimited` CPU credits, see `cpu_credits`.
- Container images, and the local-path volumes without `data_volume`, live on the root volume (`root_block_device`, 30 GB gp3 encrypted by
  default). `ebs_volumes` are attached but not formatted or mounted.
- **Data volume and replacement.** The data volume does not depend on the instance: when the instance is replaced it is stopped,
  detached and attached to the new one, which mounts it without formatting. The files are kept, but the new cluster does not know the
  old PersistentVolumes; re-create them (pointing at the old directories) or restore from backup. Grow it by raising `data_volume.size`
  (online, then `sudo resize2fs <device>` on the node). Destroying the module deletes it (`final_snapshot` keeps a snapshot).

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | ~> 1.14 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.37 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.37 |

## Modules

| Name | Source | Version |
|------|--------|---------|
| <a name="module_ec2_instance"></a> [ec2\_instance](#module\_ec2\_instance) | git::https://github.com/terraform-aws-modules/terraform-aws-ec2-instance.git | 294fb8928bc0f7e0d9ba5bea41a8236c9a7a95d9 |

## Resources

| Name | Type |
|------|------|
| [aws_ebs_volume.data](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ebs_volume) | resource |
| [aws_eip.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/eip) | resource |
| [aws_eip_association.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/eip_association) | resource |
| [aws_iam_role_policy.repo_creds](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_key_pair.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/key_pair) | resource |
| [aws_volume_attachment.data](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/volume_attachment) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_ec2_instance_type.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ec2_instance_type) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [aws_subnet.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/subnet) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_ami"></a> [ami](#input\_ami) | AMI id. Takes precedence over ami\_ssm\_parameter / ubuntu\_release. The install expects a systemd distro with cloud-init and curl. | `string` | `null` | no |
| <a name="input_ami_ssm_parameter"></a> [ami\_ssm\_parameter](#input\_ami\_ssm\_parameter) | SSM parameter holding the AMI id. Defaults to the Canonical parameter of ubuntu\_release for the architecture of instance\_type. | `string` | `null` | no |
| <a name="input_argocd"></a> [argocd](#input\_argocd) | Argo CD installed by the k3s helm controller at first boot (a HelmChart manifest dropped into the k3s auto-deploy directory).<br/>values is a yaml string passed to the chart, e.g. yamlencode({ configs = { params = { "server.insecure" = true } } }).<br/>apps installs the argocd-apps chart (Applications, AppProjects, ApplicationSets) into the same namespace once the Argo CD CRDs exist; null (default) skips it.<br/>Its values is a yaml string with applications / projects / applicationsets, see https://github.com/argoproj/argo-helm/tree/main/charts/argocd-apps.<br/>app\_of\_apps adds a root Application that points at a git path (a directory of manifests, or helm value\_files), plus an AppProject named project<br/>(created unless it is "default"). It is merged into the argocd-apps values, so it enables the chart on its own and can be combined with apps.values.<br/>Private repos need argocd\_repo\_credentials.<br/>Changing any of it later has no effect on an existing instance, see the README. | <pre>object({<br/>    enabled       = optional(bool, true)<br/>    namespace     = optional(string, "argocd")<br/>    release_name  = optional(string, "argocd")<br/>    chart_repo    = optional(string, "https://argoproj.github.io/argo-helm")<br/>    chart_name    = optional(string, "argo-cd")<br/>    chart_version = optional(string, "10.10.5")<br/>    values        = optional(string, "")<br/>    timeout       = optional(string, "10m")<br/>    apps = optional(object({<br/>      release_name  = optional(string, "argocd-apps")<br/>      chart_repo    = optional(string, "https://argoproj.github.io/argo-helm")<br/>      chart_name    = optional(string, "argocd-apps")<br/>      chart_version = optional(string, "2.0.7")<br/>      values        = optional(string, "")<br/>      timeout       = optional(string, "10m")<br/>    }))<br/>    app_of_apps = optional(object({<br/>      name                = optional(string, "apps")<br/>      project             = optional(string, "cluster-addons")<br/>      repo_url            = string<br/>      target_revision     = optional(string, "HEAD")<br/>      path                = optional(string, ".")<br/>      value_files         = optional(list(string), [])<br/>      automated_prune     = optional(bool, false)<br/>      automated_self_heal = optional(bool, true)<br/>    }))<br/>  })</pre> | `{}` | no |
| <a name="input_argocd_repo_credentials"></a> [argocd\_repo\_credentials](#input\_argocd\_repo\_credentials) | Git repository credentials for Argo CD, keyed by the name of the Kubernetes secret (label argocd.argoproj.io/secret-type=repo-creds).<br/>A credential applies to every repo whose url starts with url, e.g. "https://github.com/my-org" covers the whole organization.<br/>type is one of:<br/>  deploy\_key - ssh\_private\_key (use an ssh url such as git@github.com:my-org/repo.git)<br/>  github\_app - github\_app\_id, github\_app\_installation\_id, github\_app\_private\_key (https url)<br/>  https      - username, password (a personal access token)<br/>secret\_ssm\_parameter is the name (or ARN) of an SSM parameter (SecureString) that holds the secret part instead: ssh\_private\_key for<br/>deploy\_key, github\_app\_private\_key for github\_app, password for https. It takes precedence over the inline field. The instance reads it<br/>at boot with its IAM role, so the secret never enters the Terraform state or the user data. The created role is granted ssm:GetParameter<br/>on exactly these parameters; with create\_iam\_instance\_profile = false grant it to your instance profile yourself. secret\_kms\_key\_arn is<br/>the customer managed KMS key of the parameter (kms:Decrypt is granted through SSM); leave it null for the default aws/ssm key.<br/>Inline secrets are written into the instance user data, readable by root on the instance, through the metadata service and by IAM<br/>principals allowed ec2:DescribeInstanceAttribute. Use read-only credentials. Changing them later has no effect on an existing instance,<br/>see the README. | <pre>map(object({<br/>    type                       = optional(string, "deploy_key")<br/>    url                        = string<br/>    ssh_private_key            = optional(string)<br/>    github_app_id              = optional(string)<br/>    github_app_installation_id = optional(string)<br/>    github_app_private_key     = optional(string)<br/>    username                   = optional(string)<br/>    password                   = optional(string)<br/>    secret_ssm_parameter       = optional(string)<br/>    secret_kms_key_arn         = optional(string)<br/>  }))</pre> | `{}` | no |
| <a name="input_associate_public_ip_address"></a> [associate\_public\_ip\_address](#input\_associate\_public\_ip\_address) | Assign an auto-assigned public IPv4 (it changes on stop / start, see create\_eip). Null keeps the setting of the subnet. | `bool` | `null` | no |
| <a name="input_containerd_disable_apparmor"></a> [containerd\_disable\_apparmor](#input\_containerd\_disable\_apparmor) | Run containers without the containerd AppArmor profile. Needed on Ubuntu 26.04 (AppArmor 5), where the profile blocks containers from signalling themselves (vmagent / vmalert crash on reload). Written to the containerd config-v3.toml.d drop-in dir, so k3s >= 1.31. | `bool` | `false` | no |
| <a name="input_cpu_credits"></a> [cpu\_credits](#input\_cpu\_credits) | Credit option of burstable (t*) instances: standard or unlimited. Null keeps the AWS default (unlimited for t3 / t4g). | `string` | `null` | no |
| <a name="input_create_eip"></a> [create\_eip](#input\_create\_eip) | Create an Elastic IP and associate it with the instance. Its address is added to the k3s api certificate and stays across stop / start. | `bool` | `false` | no |
| <a name="input_create_iam_instance_profile"></a> [create\_iam\_instance\_profile](#input\_create\_iam\_instance\_profile) | Create an IAM role and instance profile (with the SSM policy when ssm\_enabled). Set to false to use iam\_instance\_profile. | `bool` | `true` | no |
| <a name="input_create_key_pair"></a> [create\_key\_pair](#input\_create\_key\_pair) | Create an EC2 key pair from ssh\_public\_key. Set to false to use an existing key\_name, or none at all (SSM only). | `bool` | `true` | no |
| <a name="input_create_security_group"></a> [create\_security\_group](#input\_create\_security\_group) | Create a security group from security\_group\_ingress\_rules / security\_group\_egress\_rules. Set to false to rely on vpc\_security\_group\_ids only. | `bool` | `true` | no |
| <a name="input_data_volume"></a> [data\_volume](#input\_data\_volume) | Dedicated EBS volume for the persistent volumes of the k3s local-path storage class (the default storage class). Disabled by default.<br/>The volume is created in the availability zone of subnet\_id, formatted (ext4) at first boot if it has no filesystem, mounted at<br/>mount\_point and set as the local-path storage directory (--default-local-storage-path). It is a separate resource, so it survives a<br/>replacement of the instance and is re-attached to the new one (its data is kept, the PV objects of the old cluster are not).<br/>final\_snapshot takes a snapshot when the volume is destroyed. | <pre>object({<br/>    enabled        = optional(bool, false)<br/>    size           = optional(number, 50)<br/>    type           = optional(string, "gp3")<br/>    iops           = optional(number)<br/>    throughput     = optional(number)<br/>    encrypted      = optional(bool, true)<br/>    kms_key_id     = optional(string)<br/>    snapshot_id    = optional(string)<br/>    final_snapshot = optional(bool, false)<br/>    device_name    = optional(string, "/dev/sdf")<br/>    mount_point    = optional(string, "/var/lib/rancher/k3s/storage")<br/>    tags           = optional(map(string), {})<br/>  })</pre> | `{}` | no |
| <a name="input_disable_api_stop"></a> [disable\_api\_stop](#input\_disable\_api\_stop) | Enable stop protection. | `bool` | `null` | no |
| <a name="input_disable_api_termination"></a> [disable\_api\_termination](#input\_disable\_api\_termination) | Enable termination protection. | `bool` | `null` | no |
| <a name="input_ebs_volumes"></a> [ebs\_volumes](#input\_ebs\_volumes) | Additional EBS volumes, keyed by device name (or set device\_name). They are attached but not formatted or mounted, see data\_volume for a volume k3s uses. | <pre>map(object({<br/>    encrypted                      = optional(bool, true)<br/>    final_snapshot                 = optional(bool)<br/>    iops                           = optional(number)<br/>    kms_key_id                     = optional(string)<br/>    size                           = optional(number)<br/>    snapshot_id                    = optional(string)<br/>    tags                           = optional(map(string), {})<br/>    throughput                     = optional(number)<br/>    type                           = optional(string, "gp3")<br/>    device_name                    = optional(string)<br/>    force_detach                   = optional(bool)<br/>    skip_destroy                   = optional(bool)<br/>    stop_instance_before_detaching = optional(bool)<br/>  }))</pre> | `null` | no |
| <a name="input_iam_instance_profile"></a> [iam\_instance\_profile](#input\_iam\_instance\_profile) | Existing instance profile, used when create\_iam\_instance\_profile is false. | `string` | `null` | no |
| <a name="input_iam_role_name"></a> [iam\_role\_name](#input\_iam\_role\_name) | Name prefix of the created IAM role. Defaults to the value of name. | `string` | `null` | no |
| <a name="input_iam_role_permissions_boundary"></a> [iam\_role\_permissions\_boundary](#input\_iam\_role\_permissions\_boundary) | ARN of the permissions boundary of the created IAM role. | `string` | `null` | no |
| <a name="input_iam_role_policies"></a> [iam\_role\_policies](#input\_iam\_role\_policies) | Additional policies (name => ARN) attached to the created IAM role. | `map(string)` | `{}` | no |
| <a name="input_ignore_ami_changes"></a> [ignore\_ami\_changes](#input\_ignore\_ami\_changes) | Ignore AMI changes. The SSM parameter points at the latest image, so without this every new Ubuntu build would replace the instance (and the cluster). | `bool` | `true` | no |
| <a name="input_instance_market_options"></a> [instance\_market\_options](#input\_instance\_market\_options) | Market options, e.g. { market\_type = "spot" } for a spot instance. A single node cluster is gone when the spot instance is reclaimed. | <pre>object({<br/>    market_type = optional(string)<br/>    spot_options = optional(object({<br/>      instance_interruption_behavior = optional(string)<br/>      max_price                      = optional(string)<br/>      spot_instance_type             = optional(string)<br/>      valid_until                    = optional(string)<br/>    }))<br/>  })</pre> | `null` | no |
| <a name="input_instance_tags"></a> [instance\_tags](#input\_instance\_tags) | Additional tags for the instance only. | `map(string)` | `{}` | no |
| <a name="input_instance_type"></a> [instance\_type](#input\_instance\_type) | Instance type (e.g. t4g.medium - ARM Graviton 2 vCPU / 4 GB, t3.medium, m7g.large). k3s with Argo CD needs at least 4 GB of memory. | `string` | `"t4g.medium"` | no |
| <a name="input_ipv6_address_count"></a> [ipv6\_address\_count](#input\_ipv6\_address\_count) | Number of IPv6 addresses for the primary network interface (the subnet needs an IPv6 cidr). | `number` | `null` | no |
| <a name="input_k3s_channel"></a> [k3s\_channel](#input\_k3s\_channel) | k3s release channel (stable, latest, v1.xx). Ignored when k3s\_version is set. | `string` | `"stable"` | no |
| <a name="input_k3s_extra_args"></a> [k3s\_extra\_args](#input\_k3s\_extra\_args) | Extra args for the k3s server, e.g. ["--disable=traefik"]. | `list(string)` | `[]` | no |
| <a name="input_k3s_tls_san"></a> [k3s\_tls\_san](#input\_k3s\_tls\_san) | Additional names / IPs added to the k3s api certificate. The public IPv4 (auto-assigned or Elastic IP) is added by the module. | `list(string)` | `[]` | no |
| <a name="input_k3s_version"></a> [k3s\_version](#input\_k3s\_version) | Pin an exact k3s version (e.g. v1.36.5+k3s1). Takes precedence over k3s\_channel. | `string` | `null` | no |
| <a name="input_key_name"></a> [key\_name](#input\_key\_name) | Name of an existing EC2 key pair. Used when create\_key\_pair is false; null means no ssh key (reach the instance through SSM). | `string` | `null` | no |
| <a name="input_key_pair_name"></a> [key\_pair\_name](#input\_key\_pair\_name) | Name of the created key pair. Defaults to the value of name. | `string` | `null` | no |
| <a name="input_metadata_options"></a> [metadata\_options](#input\_metadata\_options) | Instance metadata service. The default (IMDSv2 only, hop limit 1) keeps pods away from it, and with it from the user data (see the README). | <pre>object({<br/>    http_endpoint               = optional(string, "enabled")<br/>    http_protocol_ipv6          = optional(string)<br/>    http_put_response_hop_limit = optional(number, 1)<br/>    http_tokens                 = optional(string, "required")<br/>    instance_metadata_tags      = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_monitoring"></a> [monitoring](#input\_monitoring) | Enable detailed (1 minute) CloudWatch monitoring. | `bool` | `null` | no |
| <a name="input_name"></a> [name](#input\_name) | Name of the instance (Name tag), also used for the created key pair, security group and IAM role. | `string` | n/a | yes |
| <a name="input_placement_group"></a> [placement\_group](#input\_placement\_group) | Name of an existing placement group. | `string` | `null` | no |
| <a name="input_private_ip"></a> [private\_ip](#input\_private\_ip) | Fixed private IPv4 inside subnet\_id. Auto-assigned when null. | `string` | `null` | no |
| <a name="input_region"></a> [region](#input\_region) | Region of every resource. Defaults to the region of the provider. | `string` | `null` | no |
| <a name="input_root_block_device"></a> [root\_block\_device](#input\_root\_block\_device) | Root volume. It holds the container images and the local-path volumes of k3s. | <pre>object({<br/>    delete_on_termination = optional(bool)<br/>    encrypted             = optional(bool, true)<br/>    iops                  = optional(number)<br/>    kms_key_id            = optional(string)<br/>    tags                  = optional(map(string))<br/>    throughput            = optional(number)<br/>    size                  = optional(number, 30)<br/>    type                  = optional(string, "gp3")<br/>  })</pre> | `{}` | no |
| <a name="input_security_group_egress_rules"></a> [security\_group\_egress\_rules](#input\_security\_group\_egress\_rules) | Egress rules of the created security group. k3s needs outbound https (get.k3s.io, github releases, container registries, helm repos). | <pre>map(object({<br/>    cidr_ipv4                    = optional(string)<br/>    cidr_ipv6                    = optional(string)<br/>    description                  = optional(string)<br/>    from_port                    = optional(number)<br/>    ip_protocol                  = optional(string, "tcp")<br/>    prefix_list_id               = optional(string)<br/>    referenced_security_group_id = optional(string)<br/>    tags                         = optional(map(string), {})<br/>    to_port                      = optional(number)<br/>  }))</pre> | <pre>{<br/>  "ipv4_default": {<br/>    "cidr_ipv4": "0.0.0.0/0",<br/>    "description": "Allow all IPv4 traffic",<br/>    "ip_protocol": "-1"<br/>  },<br/>  "ipv6_default": {<br/>    "cidr_ipv6": "::/0",<br/>    "description": "Allow all IPv6 traffic",<br/>    "ip_protocol": "-1"<br/>  }<br/>}</pre> | no |
| <a name="input_security_group_ingress_rules"></a> [security\_group\_ingress\_rules](#input\_security\_group\_ingress\_rules) | Ingress rules of the created security group, one source each. The default opens ssh, http and https to the whole internet: restrict ssh (or drop it and use SSM) for anything but a lab. | <pre>map(object({<br/>    cidr_ipv4                    = optional(string)<br/>    cidr_ipv6                    = optional(string)<br/>    description                  = optional(string)<br/>    from_port                    = optional(number)<br/>    ip_protocol                  = optional(string, "tcp")<br/>    prefix_list_id               = optional(string)<br/>    referenced_security_group_id = optional(string)<br/>    tags                         = optional(map(string), {})<br/>    to_port                      = optional(number)<br/>  }))</pre> | <pre>{<br/>  "http_ipv4": {<br/>    "cidr_ipv4": "0.0.0.0/0",<br/>    "description": "http",<br/>    "from_port": 80,<br/>    "to_port": 80<br/>  },<br/>  "http_ipv6": {<br/>    "cidr_ipv6": "::/0",<br/>    "description": "http",<br/>    "from_port": 80,<br/>    "to_port": 80<br/>  },<br/>  "https_ipv4": {<br/>    "cidr_ipv4": "0.0.0.0/0",<br/>    "description": "https",<br/>    "from_port": 443,<br/>    "to_port": 443<br/>  },<br/>  "https_ipv6": {<br/>    "cidr_ipv6": "::/0",<br/>    "description": "https",<br/>    "from_port": 443,<br/>    "to_port": 443<br/>  },<br/>  "ssh_ipv4": {<br/>    "cidr_ipv4": "0.0.0.0/0",<br/>    "description": "ssh",<br/>    "from_port": 22,<br/>    "to_port": 22<br/>  },<br/>  "ssh_ipv6": {<br/>    "cidr_ipv6": "::/0",<br/>    "description": "ssh",<br/>    "from_port": 22,<br/>    "to_port": 22<br/>  }<br/>}</pre> | no |
| <a name="input_security_group_name"></a> [security\_group\_name](#input\_security\_group\_name) | Name prefix of the created security group. Defaults to the value of name. | `string` | `null` | no |
| <a name="input_ssh_public_key"></a> [ssh\_public\_key](#input\_ssh\_public\_key) | Public key material for the new key pair. Required when create\_key\_pair is true. | `string` | `null` | no |
| <a name="input_ssh_user"></a> [ssh\_user](#input\_ssh\_user) | Login user of the AMI, used in kubeconfig\_command (ubuntu for the Canonical images). | `string` | `"ubuntu"` | no |
| <a name="input_ssm_enabled"></a> [ssm\_enabled](#input\_ssm\_enabled) | Attach AmazonSSMManagedInstanceCore to the created role, for Session Manager shell and port forwarding (the Ubuntu AMIs ship the agent). | `bool` | `true` | no |
| <a name="input_subnet_id"></a> [subnet\_id](#input\_subnet\_id) | Subnet to launch the instance in. The security group is created in its VPC. | `string` | n/a | yes |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags applied to every created resource. | `map(string)` | `{}` | no |
| <a name="input_ubuntu_release"></a> [ubuntu\_release](#input\_ubuntu\_release) | Ubuntu release of the AMI (e.g. 26.04, 24.04). The architecture (arm64 / amd64) follows instance\_type. Ignored when ami or ami\_ssm\_parameter is set. | `string` | `"26.04"` | no |
| <a name="input_user_data_replace_on_change"></a> [user\_data\_replace\_on\_change](#input\_user\_data\_replace\_on\_change) | Replace the instance when the generated user data changes. When false a change stops / starts the instance and has no other effect, see the README. | `bool` | `false` | no |
| <a name="input_vpc_security_group_ids"></a> [vpc\_security\_group\_ids](#input\_vpc\_security\_group\_ids) | Existing security groups to attach, in addition to the created one (if any). | `list(string)` | `[]` | no |
| <a name="input_wireguard"></a> [wireguard](#input\_wireguard) | WireGuard installed on the instance through cloud-init (the wireguard package, /etc/wireguard/<interface>.conf, wg-quick@<interface>). Disabled by default.<br/>config\_template is the path of the raw WireGuard config, rendered with templatefile(). Available template variables:<br/>  private\_key  - content of private\_key\_file (read by the module, never passed through a variable)<br/>  listen\_port, interface<br/>  one variable per entry of secret\_files (name => file path, e.g. a PresharedKey) and per entry of template\_vars (name => plain value)<br/>Paths are relative to the directory Terraform runs in, use "${path.module}/..." in the caller. A literal "${" in the config has to be written "$$${".<br/>ip\_forward turns on ipv4/ipv6 forwarding (needed when the instance routes traffic for the peers).<br/>open\_security\_group adds an inbound udp rule for listen\_port to the created security group, one per entry of source\_cidrs. It has no effect with<br/>create\_security\_group = false: open the port in your own security group.<br/>Changing any of it later has no effect on an existing instance, see the README. | <pre>object({<br/>    enabled             = optional(bool, false)<br/>    interface           = optional(string, "wg0")<br/>    listen_port         = optional(number, 51820)<br/>    config_template     = optional(string)<br/>    private_key_file    = optional(string)<br/>    secret_files        = optional(map(string), {})<br/>    template_vars       = optional(map(string), {})<br/>    ip_forward          = optional(bool, false)<br/>    open_security_group = optional(bool, true)<br/>    source_cidrs        = optional(list(string), ["0.0.0.0/0", "::/0"])<br/>  })</pre> | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_ami"></a> [ami](#output\_ami) | AMI the instance was launched from. |
| <a name="output_argocd_admin_password_command"></a> [argocd\_admin\_password\_command](#output\_argocd\_admin\_password\_command) | Command that prints the initial Argo CD admin password (kubectl must use the kubeconfig from kubeconfig\_command). Null when Argo CD is disabled. |
| <a name="output_argocd_namespace"></a> [argocd\_namespace](#output\_argocd\_namespace) | Namespace Argo CD is installed into, null when Argo CD is disabled. |
| <a name="output_argocd_port_forward_command"></a> [argocd\_port\_forward\_command](#output\_argocd\_port\_forward\_command) | Command that exposes the Argo CD UI on https://localhost:8080. Null when Argo CD is disabled. |
| <a name="output_availability_zone"></a> [availability\_zone](#output\_availability\_zone) | Availability zone of the instance. |
| <a name="output_data_volume_id"></a> [data\_volume\_id](#output\_data\_volume\_id) | ID of the data volume of the local-path storage class, null when data\_volume is disabled. |
| <a name="output_eip_allocation_id"></a> [eip\_allocation\_id](#output\_eip\_allocation\_id) | Allocation ID of the Elastic IP, null when create\_eip is false. |
| <a name="output_iam_instance_profile_arn"></a> [iam\_instance\_profile\_arn](#output\_iam\_instance\_profile\_arn) | ARN of the created instance profile, null when create\_iam\_instance\_profile is false. |
| <a name="output_iam_role_arn"></a> [iam\_role\_arn](#output\_iam\_role\_arn) | ARN of the created IAM role, null when create\_iam\_instance\_profile is false. |
| <a name="output_iam_role_name"></a> [iam\_role\_name](#output\_iam\_role\_name) | Name of the created IAM role, null when create\_iam\_instance\_profile is false. |
| <a name="output_instance_arn"></a> [instance\_arn](#output\_instance\_arn) | ARN of the instance. |
| <a name="output_instance_id"></a> [instance\_id](#output\_instance\_id) | ID of the instance. |
| <a name="output_ipv6_addresses"></a> [ipv6\_addresses](#output\_ipv6\_addresses) | IPv6 addresses of the instance. |
| <a name="output_key_name"></a> [key\_name](#output\_key\_name) | Name of the key pair of the instance (created or existing), null without one. |
| <a name="output_kubeconfig_command"></a> [kubeconfig\_command](#output\_kubeconfig\_command) | Command that writes a kubeconfig pointing at the public IPv4 to ./k3s.yaml (over ssh). Available once k3s is up (1-3 minutes after the instance is created). Null without a public IPv4 or an ssh key. |
| <a name="output_private_ip"></a> [private\_ip](#output\_private\_ip) | Private IPv4 address of the instance. |
| <a name="output_public_dns"></a> [public\_dns](#output\_public\_dns) | Public DNS name of the instance (needs DNS hostnames enabled in the VPC). |
| <a name="output_public_ip"></a> [public\_ip](#output\_public\_ip) | Public IPv4 address: the Elastic IP when create\_eip is true, else the auto-assigned one (null without). |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | ID of the created security group, null when create\_security\_group is false. |
| <a name="output_ssm_api_port_forward_command"></a> [ssm\_api\_port\_forward\_command](#output\_ssm\_api\_port\_forward\_command) | Command that forwards the k3s api to localhost:6443 through Session Manager, the kubeconfig works unchanged then (server 127.0.0.1). Null when ssm\_enabled is false. |
| <a name="output_ssm_kubeconfig_command"></a> [ssm\_kubeconfig\_command](#output\_ssm\_kubeconfig\_command) | Command that prints the kubeconfig through Session Manager (no ssh, no public IP needed; strip the session banner lines). Null when ssm\_enabled is false. |
| <a name="output_wireguard_endpoint"></a> [wireguard\_endpoint](#output\_wireguard\_endpoint) | Endpoint (public IPv4:port) peers connect to. Null when WireGuard is disabled or the instance has no public IPv4. |
<!-- END_TF_DOCS -->
