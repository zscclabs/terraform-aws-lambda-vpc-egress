# Offline tests: mocked AWS, real random and archive providers.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }

  mock_data "aws_subnet" {
    defaults = {
      vpc_id = "vpc-0aaaabbbbccccdddd"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_data "aws_route_tables" {
    defaults = {
      ids = []
    }
  }

  mock_data "aws_route_table" {
    defaults = {
      id = "rtb-0123456789abcdef0"
      routes = [{
        cidr_block                 = "0.0.0.0/0"
        transit_gateway_id         = "tgw-0123456789abcdef0"
        gateway_id                 = ""
        nat_gateway_id             = ""
        carrier_gateway_id         = ""
        core_network_arn           = ""
        destination_prefix_list_id = ""
        egress_only_gateway_id     = ""
        instance_id                = ""
        ipv6_cidr_block            = ""
        local_gateway_id           = ""
        network_interface_id       = ""
        vpc_endpoint_id            = ""
        vpc_peering_connection_id  = ""
      }]
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn = "arn:aws:lambda:us-east-1:111122223333:function:mock"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-east-1:111122223333:log-group:mock"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::111122223333:role/mock"
    }
  }
}

variables {
  subnet_ids = ["subnet-0123456789abcdef0", "subnet-0fedcba9876543210"]
}

run "naming" {
  command = apply

  assert {
    condition     = can(regex("^[a-z0-9]{8}$", random_string.suffix.result))
    error_message = "Suffix must be 8 lowercase alphanumeric characters."
  }

  assert {
    condition     = output.function_name == "ipinfo-fn-${random_string.suffix.result}"
    error_message = "Unexpected function name: ${output.function_name}"
  }

  assert {
    condition     = can(regex("^ipinfo-fn-[a-z0-9]{8}$", output.function_name))
    error_message = "Function name does not follow <prefix>-fn-<suffix>."
  }

  assert {
    condition     = can(regex("^ipinfo-schedule-[a-z0-9]{8}$", output.schedule_name))
    error_message = "Schedule name does not follow <prefix>-schedule-<suffix>."
  }

  assert {
    condition     = module.ipinfo_lambda.lambda_role_arn != "" && module.ipinfo_lambda.scheduler_role_arn != ""
    error_message = "Role ARNs must be set."
  }

  assert {
    condition     = output.log_group_name == "/aws/lambda/${output.function_name}"
    error_message = "Log group must be /aws/lambda/<function name>."
  }
}

run "module_wiring" {
  command = apply

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix = "ipinfo"
    name_suffix = "k3x9m2qa"
    source_dir  = "./src"
    environment = { TARGET_URL = "https://ipinfo.io/json" }
  }

  assert {
    condition     = aws_iam_role.lambda.name == "ipinfo-lambda-role-k3x9m2qa"
    error_message = "Lambda role name: ${aws_iam_role.lambda.name}"
  }

  assert {
    condition     = aws_iam_role.scheduler.name == "ipinfo-scheduler-role-k3x9m2qa"
    error_message = "Scheduler role name: ${aws_iam_role.scheduler.name}"
  }

  assert {
    condition     = aws_security_group.lambda.name == "ipinfo-lambda-sg-k3x9m2qa"
    error_message = "SG name: ${aws_security_group.lambda.name}"
  }

  assert {
    condition     = aws_security_group.lambda.vpc_id == "vpc-0aaaabbbbccccdddd"
    error_message = "SG must be in the subnets' VPC."
  }

  assert {
    condition     = toset(aws_lambda_function.this.vpc_config[0].subnet_ids) == toset(var.subnet_ids)
    error_message = "Lambda must use exactly the given subnets."
  }

  assert {
    condition     = toset(aws_lambda_function.this.vpc_config[0].security_group_ids) == toset([aws_security_group.lambda.id])
    error_message = "Lambda must use only the module's SG."
  }

  assert {
    condition     = aws_lambda_function.this.runtime == "python3.13" && aws_lambda_function.this.architectures[0] == "arm64"
    error_message = "Lambda must run python3.13 on arm64."
  }

  assert {
    condition     = aws_lambda_function.this.environment[0].variables["TARGET_URL"] == "https://ipinfo.io/json"
    error_message = "TARGET_URL must be passed to the function."
  }

  assert {
    condition     = aws_scheduler_schedule.this.target[0].arn == aws_lambda_function.this.arn
    error_message = "Schedule must target the function."
  }

  assert {
    condition     = aws_scheduler_schedule.this.target[0].role_arn == aws_iam_role.scheduler.arn
    error_message = "Schedule must use the scheduler role."
  }

  assert {
    condition     = aws_scheduler_schedule.this.schedule_expression == "rate(5 minutes)" && aws_scheduler_schedule.this.state == "ENABLED"
    error_message = "Default schedule must be an enabled rate(5 minutes)."
  }

  assert {
    condition     = aws_vpc_security_group_egress_rule.https.from_port == 443 && aws_vpc_security_group_egress_rule.https.to_port == 443 && aws_vpc_security_group_egress_rule.https.ip_protocol == "tcp"
    error_message = "The only egress rule must be TCP 443."
  }

  # EC2 only accepts these characters in SG and SG-rule descriptions.
  assert {
    condition = alltrue([
      for d in [aws_security_group.lambda.description, aws_vpc_security_group_egress_rule.https.description] :
      can(regex("^[a-zA-Z0-9. _:/()#,@\\[\\]+=&;{}!$*-]{0,255}$", d))
    ])
    error_message = "SG or SG rule description contains characters EC2 rejects."
  }

  assert {
    condition     = length(aws_security_group.lambda.ingress) == 0
    error_message = "The SG must have no ingress rules."
  }

  assert {
    condition     = length(data.aws_route_table.effective) == 2
    error_message = "One route table lookup per subnet expected."
  }

  assert {
    condition     = !contains(keys(aws_lambda_function.this.environment[0].variables), "EXTRA_CA_CERTS_DIR")
    error_message = "EXTRA_CA_CERTS_DIR must not be set when no extra CA certs are given."
  }

  assert {
    condition     = toset([for s in data.archive_file.code.source : s.filename]) == toset(["handler.py", "tls_inspection.py", "trust_store.py"])
    error_message = "Without extra CAs the zip must hold exactly the code files."
  }
}

run "ca_cert_packaging" {
  command = plan

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix    = "ipinfo"
    source_dir     = "./src"
    extra_ca_certs = { "zscaler-root-ca" = file("./certs/zscaler-root-ca.crt") }
  }

  assert {
    condition     = aws_lambda_function.this.environment[0].variables["EXTRA_CA_CERTS_DIR"] == "/var/task/certs"
    error_message = "EXTRA_CA_CERTS_DIR must point at the packaged certs."
  }

  assert {
    condition     = toset([for s in data.archive_file.code.source : s.filename]) == toset(["handler.py", "tls_inspection.py", "trust_store.py", "certs/zscaler-root-ca.pem"])
    error_message = "The zip must hold the code plus certs/zscaler-root-ca.pem."
  }

  # Only the PEM block is packaged; the text dump in the .crt file is stripped.
  assert {
    condition = alltrue([
      for s in data.archive_file.code.source :
      startswith(s.content, "-----BEGIN CERTIFICATE-----") && endswith(s.content, "-----END CERTIFICATE-----\n")
      if s.filename == "certs/zscaler-root-ca.pem"
    ])
    error_message = "Packaged cert must be the bare PEM block."
  }
}

run "example_ships_zscaler_ca" {
  command = plan

  assert {
    condition     = length(var.extra_ca_cert_files) == 1 && var.extra_ca_cert_files[0] == "certs/zscaler-root-ca.crt"
    error_message = "The example must ship the Zscaler root CA by default."
  }
}

run "rejects_non_pem_cert" {
  command = plan

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix    = "ipinfo"
    source_dir     = "./src"
    extra_ca_certs = { bad = "not a certificate" }
  }

  expect_failures = [var.extra_ca_certs]
}

run "rejects_bad_cert_name" {
  command = plan

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix    = "ipinfo"
    source_dir     = "./src"
    extra_ca_certs = { "bad name" = file("./certs/zscaler-root-ca.crt") }
  }

  expect_failures = [var.extra_ca_certs]
}

run "schedule_can_be_disabled" {
  command = plan

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix      = "ipinfo"
    source_dir       = "./src"
    schedule_enabled = false
  }

  assert {
    condition     = aws_scheduler_schedule.this.state == "DISABLED"
    error_message = "schedule_enabled = false must disable the schedule."
  }

  assert {
    condition     = aws_lambda_function.this.function_name == "ipinfo-fn"
    error_message = "Empty suffix must not leave a trailing hyphen."
  }
}

run "rejects_empty_subnets" {
  command = plan

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix = "ipinfo"
    source_dir  = "./src"
    subnet_ids  = []
  }

  expect_failures = [var.subnet_ids]
}

run "rejects_malformed_subnet" {
  command = plan

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix = "ipinfo"
    source_dir  = "./src"
    subnet_ids  = ["sn-12345"]
  }

  expect_failures = [var.subnet_ids]
}

run "rejects_bad_schedule" {
  command = plan

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix         = "ipinfo"
    source_dir          = "./src"
    schedule_expression = "every 5 minutes"
  }

  expect_failures = [var.schedule_expression]
}

run "rejects_bad_retention" {
  command = plan

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix        = "ipinfo"
    source_dir         = "./src"
    log_retention_days = 10
  }

  expect_failures = [var.log_retention_days]
}

run "rejects_bad_timeout" {
  command = plan

  module {
    source = "../../modules/scheduled-vpc-lambda"
  }

  variables {
    name_prefix = "ipinfo"
    source_dir  = "./src"
    timeout     = 1000
  }

  expect_failures = [var.timeout]
}
