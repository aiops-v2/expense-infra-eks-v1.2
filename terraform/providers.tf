provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}

# Both in-cluster providers fetch a short-lived token with the AWS CLI on every
# run (no static token in state). Run Terraform as var.admin_principal_arn: it is
# the only principal with an access entry.

provider "kubernetes" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.aws_region]
  }
}

# helm provider v3: `kubernetes` and `exec` are attributes (= { ... }), not blocks.
# The provider embeds Helm: no helm CLI is needed on the laptop. Its repo list
# and cache live under .terraform/, so a local Helm install (stale repos,
# missing index files) cannot break plan/apply. Charts are fetched by URL.
provider "helm" {
  repository_config_path = "${path.module}/.terraform/helm/repositories.yaml"
  repository_cache       = "${path.module}/.terraform/helm/cache"

  kubernetes = {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.aws_region]
    }
  }
}
