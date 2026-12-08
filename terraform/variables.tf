variable "project" {
  description = "Project tag on everything and the prefix for resource names."
  type        = string
  default     = "expense"
}

variable "environment" {
  description = "Environment tag."
  type        = string
  default     = "dev"
}

variable "aws_region" {
  description = "AWS region for the whole stack."
  type        = string
}

variable "cluster_name" {
  description = "EKS cluster name. Part 2 also uses it as the Prometheus `cluster` external label."
  type        = string
  default     = "expense-eks"
}

variable "cluster_version" {
  description = "Kubernetes version of the control plane and nodes (latest in EKS standard support at build time)."
  type        = string
  default     = "1.37"
}

variable "vpc_cidr" {
  description = "VPC CIDR."
  type        = string
  default     = "10.20.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) <= 16
    error_message = "vpc_cidr must be a valid CIDR of /16 or larger (the subnets are /20 and /24 slices of it)."
  }
}

variable "node_instance_type" {
  description = "Instance type of the managed node group. t3.micro holds too few pods for this course."
  type        = string
  default     = "t3.medium"
}

variable "node_count" {
  description = "Desired node count (the node group scales between 2 and 3)."
  type        = number
  default     = 2

  validation {
    condition     = var.node_count >= 2 && var.node_count <= 3
    error_message = "node_count must be 2 or 3."
  }
}

variable "node_capacity_type" {
  description = "SPOT (cheap, can be reclaimed mid-class) or ON_DEMAND."
  type        = string
  default     = "SPOT"

  validation {
    condition     = contains(["SPOT", "ON_DEMAND"], var.node_capacity_type)
    error_message = "node_capacity_type must be SPOT or ON_DEMAND."
  }
}

variable "domain_name" {
  description = "Existing Route 53 PUBLIC hosted zone, e.g. example.com. The stack adds <hostname>.<domain> records and a *.<domain> certificate."
  type        = string
}

variable "hostnames" {
  description = "Sub-domain per route; FQDN = <value>.<domain_name>"
  type = object({
    app          = string
    grafana      = string
    prometheus   = string
    alertmanager = string
  })
  default = {
    app          = "expense"
    grafana      = "grafana"
    prometheus   = "prometheus"
    alertmanager = "alertmanager"
  }
}

variable "admin_principal_arn" {
  description = "IAM user/role ARN that gets AmazonEKSClusterAdminPolicy. Run Terraform as this principal: the kubernetes/helm providers authenticate with it."
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:(user|role)/", var.admin_principal_arn))
    error_message = "admin_principal_arn must be an IAM user or role ARN (for SSO use the role ARN, not the assumed-role session ARN)."
  }
}

variable "additional_admin_principal_arns" {
  description = "Extra IAM user/role ARNs that get the same access entry as admin_principal_arn (AmazonEKSClusterAdminPolicy, cluster scope)."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for a in var.additional_admin_principal_arns : can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:(user|role)/", a))])
    error_message = "Each additional_admin_principal_arns entry must be an IAM user or role ARN (for SSO use the role ARN, not the assumed-role session ARN)."
  }

  validation {
    condition     = length(distinct(var.additional_admin_principal_arns)) == length(var.additional_admin_principal_arns) && !contains(var.additional_admin_principal_arns, var.admin_principal_arn)
    error_message = "additional_admin_principal_arns must not repeat an ARN or contain admin_principal_arn (EKS allows one access entry per principal)."
  }
}

variable "admin_cidrs" {
  description = "Who may open Grafana/Prometheus/Alertmanager, reach the public EKS API, and SSH to the workstation. 1-4 entries: an ALB rule allows 5 condition values and the host header uses one. The laptop running Terraform must be in it."
  type        = list(string)

  validation {
    condition     = length(var.admin_cidrs) >= 1 && length(var.admin_cidrs) <= 4
    error_message = "admin_cidrs needs 1 to 4 entries (ALB rule limit). For a larger class, use a VPN/NAT IP."
  }

  validation {
    condition     = alltrue([for c in var.admin_cidrs : can(cidrhost(c, 0)) && c != "0.0.0.0/0"])
    error_message = "Each admin_cidrs entry must be a valid CIDR such as 203.0.113.10/32, and not 0.0.0.0/0."
  }
}

variable "lb_controller_chart_version" {
  description = "aws-load-balancer-controller chart version. policies/aws-load-balancer-controller.json must be the IAM policy published for the same release."
  type        = string
  default     = "3.7.0"
}

variable "metrics_server_chart_version" {
  description = "metrics-server chart version."
  type        = string
  default     = "3.14.0"
}

# ---- Workstation (workstation.tf) --------------------------------------------

variable "enable_workstation" {
  description = "Create the expense-ws workstation (EC2 + SG + IAM role + access entry). false skips all of it."
  type        = bool
  default     = true
}

variable "workstation_ami_name" {
  description = "Name or name pattern of the JoinDevOps AMI, e.g. \"Redhat-9-DevOps-Practice*\". The most recent match is used."
  type        = string
}

variable "workstation_ami_owner" {
  description = "AWS account ID that owns the workstation AMI."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.workstation_ami_owner))
    error_message = "workstation_ami_owner must be a 12-digit AWS account ID."
  }
}

variable "workstation_user" {
  description = "Default login user of the AMI. Gets the kubeconfig and the shell setup."
  type        = string
  default     = "ec2-user"
}

variable "workstation_instance_type" {
  description = "Workstation instance type. Only CLIs run there."
  type        = string
  default     = "t3.micro"
}

variable "workstation_volume_size" {
  description = "Root volume in GB (gp3). Must be at least the AMI snapshot size."
  type        = number
  default     = 20
}

variable "workstation_key_name" {
  description = "EC2 key pair for SSH. null if the AMI uses password login."
  type        = string
  default     = null
}

variable "helm_version" {
  description = "Helm release installed on the workstation (latest stable at build time)."
  type        = string
  default     = "v4.3.3"
}

variable "k9s_version" {
  description = "k9s release installed on the workstation (latest stable at build time)."
  type        = string
  default     = "v0.60.0"
}
