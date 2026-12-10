variable "name_prefix" {
  description = "Prefix for every resource name, e.g. \"ipinfo\"."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,30}$", var.name_prefix))
    error_message = "name_prefix must be 1-31 characters of lowercase letters, digits and hyphens."
  }
}

variable "name_suffix" {
  description = "Random suffix shared by all resources of one deployment."
  type        = string
  default     = ""
}

variable "subnet_ids" {
  description = "Existing private subnet IDs (one VPC) that the Lambda ENIs are placed in. All egress follows these subnets' routes."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 1
    error_message = "At least one subnet ID is required."
  }

  validation {
    condition     = alltrue([for s in var.subnet_ids : can(regex("^subnet-[0-9a-f]{8,17}$", s))])
    error_message = "Each subnet ID must look like subnet-0123456789abcdef0."
  }
}

variable "source_dir" {
  description = "Directory holding the function code; it is zipped as-is."
  type        = string
}

variable "handler" {
  description = "Function entrypoint."
  type        = string
  default     = "handler.lambda_handler"
}

variable "environment" {
  description = "Environment variables for the function."
  type        = map(string)
  default     = {}
}

variable "extra_ca_certs" {
  description = "Extra CA certificates (name => PEM text) to trust in addition to the runtime's root store, e.g. a TLS inspection root CA. Text around the PEM block is ignored."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for k in keys(var.extra_ca_certs) : can(regex("^[A-Za-z0-9._-]+$", k))])
    error_message = "extra_ca_certs keys must contain only letters, digits, '.', '_' and '-'."
  }

  validation {
    condition = alltrue([
      for pem in values(var.extra_ca_certs) :
      length(regexall("-----BEGIN CERTIFICATE-----", pem)) == 1 &&
      can(regex("-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\\s]+-----END CERTIFICATE-----", pem))
    ])
    error_message = "Each extra_ca_certs value must contain exactly one PEM certificate block."
  }
}

variable "timeout" {
  description = "Function timeout in seconds."
  type        = number
  default     = 15

  validation {
    condition     = var.timeout >= 1 && var.timeout <= 900
    error_message = "timeout must be between 1 and 900 seconds."
  }
}

variable "memory_size" {
  description = "Function memory in MB."
  type        = number
  default     = 128

  validation {
    condition     = var.memory_size >= 128 && var.memory_size <= 10240
    error_message = "memory_size must be between 128 and 10240 MB."
  }
}

variable "schedule_expression" {
  description = "EventBridge Scheduler expression: rate(...), cron(...) or at(...)."
  type        = string
  default     = "rate(5 minutes)"

  validation {
    condition     = can(regex("^(rate|cron|at)\\(.+\\)$", var.schedule_expression))
    error_message = "schedule_expression must be rate(...), cron(...) or at(...)."
  }
}

variable "schedule_timezone" {
  description = "IANA timezone for cron/at expressions."
  type        = string
  default     = "UTC"
}

variable "schedule_enabled" {
  description = "Whether the schedule is ENABLED (true) or DISABLED (false)."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention for the function's log group."
  type        = number
  default     = 14

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be a value CloudWatch Logs accepts (1, 3, 5, 7, 14, 30, 60, 90, ...)."
  }
}

variable "tags" {
  description = "Extra tags for the module's resources (provider default_tags still apply)."
  type        = map(string)
  default     = {}
}
