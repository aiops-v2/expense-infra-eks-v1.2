output "cluster_name" {
  value = module.eks.cluster_name
}

output "region" {
  value = var.aws_region
}

output "update_kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${var.aws_region} --name ${module.eks.cluster_name}"
}

output "target_group_arns" {
  description = "Read by Part 2 scripts/generate-values.sh."
  value       = { for k, tg in aws_lb_target_group.route : k => tg.arn }
}

output "urls" {
  value = { for k, fqdn in local.fqdns : k => "https://${fqdn}" }
}

output "alb_dns_name" {
  value = aws_lb.main.dns_name
}

output "alb_security_group_id" {
  value = aws_security_group.alb.id
}

output "node_security_group_id" {
  value = module.eks.node_security_group_id
}

output "cluster_primary_security_group_id" {
  value = module.eks.cluster_primary_security_group_id
}

output "vpc_id" {
  value = module.vpc.vpc_id
}

output "vpc_cidr" {
  value = module.vpc.vpc_cidr_block
}

# ---- Workstation (null when enable_workstation = false) ----------------------

output "workstation_public_ip" {
  value = try(aws_instance.workstation[0].public_ip, null)
}

output "workstation_ssh" {
  value = try("ssh ${var.workstation_user}@${aws_instance.workstation[0].public_ip}", null)
}

output "workstation_role_arn" {
  value = try(aws_iam_role.workstation[0].arn, null)
}

output "next_steps" {
  # try(): HCL evaluates both branches, and [0] does not exist when disabled.
  value = var.enable_workstation ? try(<<-EOT
    1. ssh ${var.workstation_user}@${aws_instance.workstation[0].public_ip}
       (first boot takes a few minutes; log: /var/log/workstation-setup.log)
    2. ws-check    # AWS CLI v2, kubectl, helm, identity ${aws_iam_role.workstation[0].name}, nodes Ready
    3. Grafana / Prometheus / Alertmanager: open them in the laptop browser (404 from the workstation)
    EOT
  , null) : <<-EOT
    Workstation disabled. From the laptop (its IP must be in admin_cidrs):
      aws eks update-kubeconfig --region ${var.aws_region} --name ${module.eks.cluster_name}
    EOT
}
