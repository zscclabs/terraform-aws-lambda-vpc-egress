resource "random_string" "suffix" {
  length  = 8
  numeric = true
  lower   = true
  upper   = false
  special = false
}

module "ipinfo_lambda" {
  source = "../../modules/scheduled-vpc-lambda"

  name_prefix         = var.name_prefix
  name_suffix         = random_string.suffix.result
  subnet_ids          = var.subnet_ids
  source_dir          = "${path.module}/src"
  schedule_expression = var.schedule_expression

  environment = {
    TARGET_URL = "https://ipinfo.io/json"
  }

  # Name each cert after its file, minus the extension: certs/zscaler-root-ca.crt -> zscaler-root-ca
  extra_ca_certs = {
    for f in var.extra_ca_cert_files :
    replace(basename(f), "/\\.(crt|pem|cer)$/", "") => file("${path.module}/${f}")
  }
}
