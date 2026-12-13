provider "aws" {
  region = var.region
}

# a public subnet of the default VPC
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

module "k3s" {
  source = "../.."

  name           = "k3s-single"
  ssh_public_key = var.ssh_public_key
  tags           = { managed-by = "terraform" }

  subnet_id  = sort(data.aws_subnets.default.ids)[0]
  create_eip = true # stable address, also in the api certificate

  # ssh and k3s api restricted to the admin address
  security_group_ingress_rules = {
    ssh        = { description = "ssh", from_port = 22, to_port = 22, cidr_ipv4 = var.admin_cidr }
    k3s_api    = { description = "k3s api", from_port = 6443, to_port = 6443, cidr_ipv4 = var.admin_cidr }
    http_ipv4  = { description = "http", from_port = 80, to_port = 80, cidr_ipv4 = "0.0.0.0/0" }
    https_ipv4 = { description = "https", from_port = 443, to_port = 443, cidr_ipv4 = "0.0.0.0/0" }
  }

  argocd = {
    # the ui is served by traefik (k3s default ingress) over plain http behind it
    values = yamlencode({
      configs = { params = { "server.insecure" = true } }
    })

    # argocd-apps chart: a project and a sample application
    apps = {
      values = yamlencode({
        projects = {
          cluster-addons = {
            description              = "Cluster addons"
            sourceRepos              = ["*"]
            destinations             = [{ namespace = "*", server = "https://kubernetes.default.svc" }]
            clusterResourceWhitelist = [{ group = "*", kind = "*" }]
          }
        }
        applications = {
          guestbook = {
            project = "cluster-addons"
            source = {
              repoURL        = "https://github.com/argoproj/argocd-example-apps.git"
              targetRevision = "HEAD"
              path           = "guestbook"
            }
            destination = { server = "https://kubernetes.default.svc", namespace = "guestbook" }
            syncPolicy = {
              automated   = { prune = true, selfHeal = true }
              syncOptions = ["CreateNamespace=true"]
            }
          }
        }
      })
    }
  }
}
