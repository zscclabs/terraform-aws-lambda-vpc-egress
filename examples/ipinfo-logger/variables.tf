variable "region" {
  description = "AWS region of the existing VPC."
  type        = string
  default     = "us-east-1"
}

variable "profile" {
  description = "AWS CLI profile; null uses the default credential chain."
  type        = string
  default     = null
}

variable "name_prefix" {
  description = "Prefix for resource names."
  type        = string
  default     = "ipinfo"
}

variable "subnet_ids" {
  description = "Existing private subnet IDs (same VPC) whose default route provides egress (e.g. via TGW)."
  type        = list(string)
}

variable "schedule_expression" {
  description = "How often to call ipinfo.io."
  type        = string
  default     = "rate(5 minutes)"
}

variable "extra_ca_cert_files" {
  description = "CA certificate files (relative to this example) to add to the Lambda's trust store, e.g. the TLS inspection root CA. Empty list disables."
  type        = list(string)
  default     = ["certs/zscaler-root-ca.crt"]
}

variable "tags" {
  description = "Tags applied to every resource via provider default_tags."
  type        = map(string)
  default = {
    Project   = "ipinfo-logger"
    ManagedBy = "terraform"
  }
}
