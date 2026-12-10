output "function_name" {
  description = "Lambda function name."
  value       = aws_lambda_function.this.function_name
}

output "function_arn" {
  description = "Lambda function ARN."
  value       = aws_lambda_function.this.arn
}

output "log_group_name" {
  description = "CloudWatch log group of the function."
  value       = aws_cloudwatch_log_group.lambda.name
}

output "security_group_id" {
  description = "Security group attached to the Lambda ENIs."
  value       = aws_security_group.lambda.id
}

output "vpc_id" {
  description = "VPC the Lambda is attached to (derived from subnet_ids)."
  value       = local.vpc_id
}

output "schedule_name" {
  description = "EventBridge Scheduler schedule name."
  value       = aws_scheduler_schedule.this.name
}

output "lambda_role_arn" {
  description = "Lambda execution role ARN."
  value       = aws_iam_role.lambda.arn
}

output "scheduler_role_arn" {
  description = "Role EventBridge Scheduler assumes to invoke the function."
  value       = aws_iam_role.scheduler.arn
}
