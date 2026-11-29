output "role_arn" {
  description = "GitHub Secret AWS_ROLE_ARN에 등록할 값"
  value       = aws_iam_role.github_actions_ecr.arn
}

output "oidc_provider_arn" {
  description = "GitHub OIDC 공급자 ARN"
  value       = local.oidc_provider_arn
}
