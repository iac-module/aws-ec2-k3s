provider "aws" {
  region = var.region
}

# Argo CD with a private repo and a root "app of apps" Application, all in place at the first boot.
module "k3s" {
  source = "../.."

  name           = "k3s-gitops"
  ssh_public_key = var.ssh_public_key
  subnet_id      = var.subnet_id
  create_eip     = true

  # secret name => credential. It applies to every repo whose url starts with `url`.
  argocd_repo_credentials = {
    "argocd-infra-deployment-repo" = {
      type = "deploy_key"
      url  = var.gitops_repo_url
      # read by the instance at boot, never in state or user data
      secret_ssm_parameter = var.gitops_deploy_key_ssm_parameter
    }
    # github app instead (https url, covers the whole organization):
    # "argocd-github-app" = {
    #   type                       = "github_app"
    #   url                        = "https://github.com/my-org"
    #   github_app_id              = "123456"
    #   github_app_installation_id = "7654321"
    #   github_app_private_key     = file("github-app.pem")
    # }
  }

  argocd = {
    app_of_apps = {
      name            = "home"
      repo_url        = var.gitops_repo_url
      target_revision = "master"
      path            = "home" # every manifest below this directory is applied
    }
  }
}
