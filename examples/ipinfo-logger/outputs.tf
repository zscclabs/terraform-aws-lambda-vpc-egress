output "name_suffix" {
  description = "Random suffix shared by all resources."
  value       = random_string.suffix.result
}

output "function_name" {
  value = module.ipinfo_lambda.function_name
}

output "function_arn" {
  value = module.ipinfo_lambda.function_arn
}

output "log_group_name" {
  value = module.ipinfo_lambda.log_group_name
}

output "security_group_id" {
  value = module.ipinfo_lambda.security_group_id
}

output "vpc_id" {
  value = module.ipinfo_lambda.vpc_id
}

output "schedule_name" {
  value = module.ipinfo_lambda.schedule_name
}

output "tail_logs_command" {
  description = "Follow the function's logs."
  value       = "aws logs tail ${module.ipinfo_lambda.log_group_name} --follow --region ${var.region}"
}
