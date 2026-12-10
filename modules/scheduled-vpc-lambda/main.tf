locals {
  suffix = var.name_suffix == "" ? "" : "-${var.name_suffix}"

  function_name       = "${var.name_prefix}-fn${local.suffix}"
  lambda_role_name    = "${var.name_prefix}-lambda-role${local.suffix}"
  security_group_name = "${var.name_prefix}-lambda-sg${local.suffix}"
  scheduler_role_name = "${var.name_prefix}-scheduler-role${local.suffix}"
  schedule_name       = "${var.name_prefix}-schedule${local.suffix}"
  log_group_name      = "/aws/lambda/${local.function_name}"

  # Code files plus extra CA certs (PEM block only) under certs/ in the zip.
  # The function builds a merged bundle from these at cold start.
  ca_certs_dir = "/var/task/certs"
  code_files = sort([
    for f in fileset(var.source_dir, "**") : f
    if !strcontains(f, "__pycache__") && !endswith(f, ".pyc")
  ])
  ca_cert_files = {
    for name, pem in var.extra_ca_certs :
    "certs/${name}.pem" => "${regex("-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\\s]+-----END CERTIFICATE-----", pem)}\n"
  }
  environment = merge(
    var.environment,
    length(var.extra_ca_certs) > 0 ? { EXTRA_CA_CERTS_DIR = local.ca_certs_dir } : {},
  )

  vpc_ids = distinct([for s in data.aws_subnet.this : s.vpc_id])
  vpc_id  = local.vpc_ids[0]
}

data "aws_caller_identity" "current" {}

data "aws_subnet" "this" {
  for_each = toset(var.subnet_ids)
  id       = each.value
}

# ---------------------------------------------------------------------------
# Network: ENIs in the existing subnets, HTTPS-only egress, no ingress.
# DNS goes to the VPC resolver, which security groups do not filter.
# ---------------------------------------------------------------------------
resource "aws_security_group" "lambda" {
  name        = local.security_group_name
  description = "Lambda ${local.function_name}: no ingress, HTTPS egress only"
  vpc_id      = local.vpc_id
  tags        = merge(var.tags, { Name = local.security_group_name })

  lifecycle {
    precondition {
      condition     = length(local.vpc_ids) == 1
      error_message = "All subnet_ids must belong to the same VPC."
    }
  }
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.lambda.id
  description       = "HTTPS to the internet via the subnet default route"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
  tags              = merge(var.tags, { Name = "${local.security_group_name}-https" })
}

# ---------------------------------------------------------------------------
# Logs
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "lambda" {
  name              = local.log_group_name
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# ---------------------------------------------------------------------------
# Lambda execution role (least privilege)
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "lambda" {
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.lambda.arn}:*"]
  }

  # Lambda needs these to manage its VPC ENIs; they do not support resource-level scoping.
  statement {
    sid = "ManageVpcEnis"
    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeSubnets",
      "ec2:DeleteNetworkInterface",
      "ec2:AssignPrivateIpAddresses",
      "ec2:UnassignPrivateIpAddresses",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role" "lambda" {
  name               = local.lambda_role_name
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy" "lambda" {
  name   = "${local.lambda_role_name}-policy"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda.json
}

# ---------------------------------------------------------------------------
# Function: no URL, no API Gateway, no resource-based permissions.
# ---------------------------------------------------------------------------
data "archive_file" "code" {
  type        = "zip"
  output_path = "${path.root}/.terraform/build/${var.name_prefix}-code.zip"

  dynamic "source" {
    for_each = local.code_files
    content {
      filename = source.value
      content  = file("${var.source_dir}/${source.value}")
    }
  }

  dynamic "source" {
    for_each = local.ca_cert_files
    content {
      filename = source.key
      content  = source.value
    }
  }
}

resource "aws_lambda_function" "this" {
  function_name    = local.function_name
  role             = aws_iam_role.lambda.arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = var.handler
  filename         = data.archive_file.code.output_path
  source_code_hash = data.archive_file.code.output_base64sha256
  timeout          = var.timeout
  memory_size      = var.memory_size
  tags             = var.tags

  vpc_config {
    subnet_ids         = var.subnet_ids
    security_group_ids = [aws_security_group.lambda.id]
  }

  dynamic "environment" {
    for_each = length(local.environment) > 0 ? [1] : []
    content {
      variables = local.environment
    }
  }

  # ENI permissions must exist before Lambda creates the ENIs; the log
  # group must exist so Lambda does not create an unmanaged one.
  depends_on = [
    aws_iam_role_policy.lambda,
    aws_cloudwatch_log_group.lambda,
  ]
}

# ---------------------------------------------------------------------------
# Schedule (EventBridge Scheduler) with an invoke-only role
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = local.scheduler_role_name
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
  tags               = var.tags
}

resource "aws_iam_role_policy" "scheduler" {
  name = "${local.scheduler_role_name}-policy"
  role = aws_iam_role.scheduler.id
  # jsonencode (not a data source) keeps the plan quiet when only the function changes.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "InvokeThisFunctionOnly"
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.this.arn
    }]
  })
}

resource "aws_scheduler_schedule" "this" {
  name                         = local.schedule_name
  description                  = "Invokes ${local.function_name}"
  schedule_expression          = var.schedule_expression
  schedule_expression_timezone = var.schedule_timezone
  state                        = var.schedule_enabled ? "ENABLED" : "DISABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.this.arn
    role_arn = aws_iam_role.scheduler.arn

    retry_policy {
      maximum_retry_attempts = 0
    }
  }

  depends_on = [aws_iam_role_policy.scheduler]
}

# ---------------------------------------------------------------------------
# Egress sanity check: each subnet's effective route table (explicit
# association, else the VPC main table) needs a 0.0.0.0/0 route that does not
# go to an internet gateway (Lambda ENIs never get public IPs). Reported as a
# warning, never blocks apply.
# ---------------------------------------------------------------------------
data "aws_route_tables" "explicit" {
  for_each = toset(var.subnet_ids)
  vpc_id   = local.vpc_id

  filter {
    name   = "association.subnet-id"
    values = [each.value]
  }
}

data "aws_route_table" "main" {
  vpc_id = local.vpc_id

  filter {
    name   = "association.main"
    values = ["true"]
  }
}

data "aws_route_table" "effective" {
  for_each = toset(var.subnet_ids)
  route_table_id = (
    length(data.aws_route_tables.explicit[each.value].ids) > 0
    ? data.aws_route_tables.explicit[each.value].ids[0]
    : data.aws_route_table.main.id
  )
}

check "subnet_default_route" {
  assert {
    condition = alltrue([
      for rt in data.aws_route_table.effective : anytrue([
        for r in rt.routes : r.cidr_block == "0.0.0.0/0" && !startswith(coalesce(r.gateway_id, "none"), "igw-")
      ])
    ])
    error_message = "A subnet in subnet_ids has no 0.0.0.0/0 route via NAT gateway, Transit Gateway, firewall endpoint or ENI. The Lambda will not reach ipinfo.io."
  }
}
