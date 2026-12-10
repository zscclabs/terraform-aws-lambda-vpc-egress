# terraform-aws-lambda-vpc-egress

A Python Lambda that runs on a schedule, calls `https://ipinfo.io/json` and logs the response. It shows which public IP and network your VPC's egress path really uses.

- **No public endpoint.** There is no function URL, no API Gateway and no resource-based invoke permission. Only EventBridge Scheduler can invoke it, through a role limited to this one function.
- **All egress through an existing VPC.** The function attaches to existing private subnets. Its traffic follows those subnets' `0.0.0.0/0` route, for example to a Transit Gateway and an inspection/egress VPC.

## Architecture

```mermaid
flowchart LR
  subgraph acct[AWS account]
    sch[EventBridge Scheduler<br/>ipinfo-schedule-&lt;suffix&gt;] -- "sts:AssumeRole<br/>lambda:InvokeFunction" --> fn
    subgraph vpc[Existing VPC]
      subgraph sn[Existing private subnets]
        fn[Lambda ipinfo-fn-&lt;suffix&gt;<br/>Hyperplane ENI<br/>SG: egress TCP 443 only]
      end
      rt[Subnet route table<br/>0.0.0.0/0 → TGW]
    end
    cw[CloudWatch Logs<br/>/aws/lambda/ipinfo-fn-&lt;suffix&gt;]
  end
  tgw[Transit Gateway] --> insp[Inspection / egress VPC<br/>firewall + NAT]
  fn --> rt --> tgw
  insp --> ipinfo[(ipinfo.io)]
  fn -. logs via Lambda service .-> cw
```

### One invocation

```mermaid
sequenceDiagram
  participant S as EventBridge Scheduler
  participant L as Lambda (VPC ENI)
  participant R as VPC resolver
  participant T as TGW → Zscaler TLS inspection → NAT
  participant I as ipinfo.io
  participant C as CloudWatch Logs
  Note over L: cold start: merge runtime CA bundle +<br/>certs/*.pem → /tmp/ca-bundle.pem, set SSL_CERT_FILE
  S->>L: Invoke (every 5 min, no retries)
  L->>R: DNS ipinfo.io
  L->>T: HTTPS :443
  T-->>L: cert for ipinfo.io re-signed by Zscaler Root CA (trusted via merged bundle)
  T->>I: GET /json (source = central egress IP)
  I-->>L: {"ip": ..., "org": ...}
  L->>C: {"msg":"ipinfo","ip":...,"raw":{...}}
```

## Layout

```
README.md
.gitignore
modules/scheduled-vpc-lambda/      # Lambda + SG + IAM + log group + schedule (no provider config)
examples/ipinfo-logger/            # use case: provider config, random suffix, code, tests
  certs/zscaler-root-ca.crt        # TLS inspection root CA, added to the Lambda trust store
  src/handler.py                   # stdlib-only ipinfo caller
  src/trust_store.py               # merges extra CAs into the process root store at cold start
  tests/ipinfo_logger.tftest.hcl   # offline Terraform tests (mock AWS)
  tests/test_trust_store.py        # Python unit tests for the trust-store merge
  terraform.tfvars.example
```

## Naming

Names have the form `<name_prefix>-<resource>-<suffix>`. The suffix is 8 random lowercase alphanumeric characters, and every resource in a deployment shares it.

| Resource | Example |
|---|---|
| Lambda function | `ipinfo-fn-k3x9m2qa` |
| Log group | `/aws/lambda/ipinfo-fn-k3x9m2qa` |
| Lambda execution role | `ipinfo-lambda-role-k3x9m2qa` |
| Security group | `ipinfo-lambda-sg-k3x9m2qa` |
| Scheduler role | `ipinfo-scheduler-role-k3x9m2qa` |
| Schedule | `ipinfo-schedule-k3x9m2qa` |

## Inputs (`examples/ipinfo-logger`)

| Name | Default | Description |
|---|---|---|
| `subnet_ids` | **required** | Existing private subnet IDs in one VPC. Their default route is the only egress path. |
| `region` | `us-east-1` | Region of the existing VPC. |
| `profile` | `null` | AWS CLI profile; `null` uses the default credential chain. |
| `name_prefix` | `ipinfo` | Prefix for resource names. |
| `schedule_expression` | `rate(5 minutes)` | `rate(...)`, `cron(...)` or `at(...)`. |
| `extra_ca_cert_files` | `["certs/zscaler-root-ca.crt"]` | CA certificate files, relative to the example, that the Lambda trusts in addition to the runtime roots. `[]` turns this off. |
| `tags` | `{Project, ManagedBy}` | Applied to every resource through `default_tags`. |

The module also accepts `extra_ca_certs` (name → PEM text), `timeout` (15), `memory_size` (128), `schedule_timezone` (`UTC`), `schedule_enabled` (true), `log_retention_days` (14), `handler` and `environment`.

**Fixed by design:** Python 3.13 on arm64, an SG with no ingress and HTTPS-only egress, scheduler retries set to 0, and least-privilege IAM. The logs policy covers only this function's log group; the ENI actions use `*` because AWS requires it.

**Derived values:** the VPC ID comes from the subnets, and all subnets must be in one VPC (enforced by a precondition). The repo creates no network, so there are no derived CIDRs.

## Prerequisites

- Terraform >= 1.5, AWS provider >= 5.76 (needed for the `python3.13` runtime).
- Existing private subnets whose `0.0.0.0/0` route reaches the internet without a public IP: a Transit Gateway with a central egress or inspection VPC, a NAT gateway, or a firewall endpoint. A `check` block warns at plan time if a subnet has no such route or routes to an internet gateway.
- The inspection firewall must allow HTTPS (TCP 443) to `ipinfo.io`. If DNS is filtered, the subnets must also be able to resolve it.
- Free IPs in the subnets for the Lambda Hyperplane ENIs.
- ipinfo.io allows a limited number of requests without a token. At one call every 5 minutes (~8.6k a month) you stay well within that. Token handling is out of scope.

## TLS inspection (Zscaler root CA)

The egress path re-signs HTTPS traffic with the Zscaler root CA, so the Lambda has to trust that CA. The runtime's own store under `/etc/pki` can't be edited, because the Lambda filesystem is read-only apart from `/tmp`. Instead:

1. Terraform reads each file in `extra_ca_cert_files` and keeps only its `BEGIN/END CERTIFICATE` block, so a text dump in the file doesn't matter. It packages each certificate into the zip as `certs/<name>.pem` and sets `EXTRA_CA_CERTS_DIR=/var/task/certs`.
2. At cold start, `src/trust_store.py` writes `/tmp/ca-bundle.pem`: the runtime's default bundle followed by every `certs/*.pem`. It then sets `SSL_CERT_FILE` and `REQUESTS_CA_BUNDLE` to that file, so every HTTPS client in the process trusts the extra CA alongside the normal public roots.
3. It logs `trust_store: extra CAs added` once per cold start.

To rotate the CA, replace `certs/zscaler-root-ca.crt`, or add a file to `extra_ca_cert_files`, then apply. The code hash changes, so the function redeploys.

Current certificate: `CN=Zscaler Root CA`, valid until 2052-06-20, SHA-256 `B5:CA:18:B6:68:D1:D8:5B:51:E9:64:EE:06:40:7B:0D:88:E4:8D:F6:DA:AB:D5:9E:93:F5:B7:4C:29:22:99:97`.

## Deploy

```bash
cd examples/ipinfo-logger
cp terraform.tfvars.example terraform.tfvars   # set subnet_ids (and region/profile)
terraform init
terraform plan
terraform apply
```

## Verify after apply

```bash
FN=$(terraform output -raw function_name)
REGION=us-east-1

# Invoke once by hand (CLI v2)
aws lambda invoke --function-name "$FN" --region "$REGION" --cli-binary-format raw-in-base64-out /dev/stdout

# Follow the scheduled runs
aws logs tail "/aws/lambda/$FN" --follow --region "$REGION"

# Schedule state and target
aws scheduler get-schedule --name "$(terraform output -raw schedule_name)" --region "$REGION"

# Confirm the function is attached to the VPC and has no URL
aws lambda get-function-configuration --function-name "$FN" --region "$REGION" --query VpcConfig
aws lambda get-function-url-config --function-name "$FN" --region "$REGION"   # expect ResourceNotFoundException
```

The logged `ip` should be the public IP of your central egress path (the NAT or firewall behind the TGW), not an AWS Lambda service IP. If the call times out, check the subnet route, the TGW route tables and the firewall rules. If it fails with `CERTIFICATE_VERIFY_FAILED`, check that the `trust_store` log line lists the CA and that the certificate in `certs/` is the root your inspection uses.

## Tests

The tests run offline with a mocked AWS provider and the real `random` and `archive` providers.

```bash
terraform fmt -recursive -check
(cd modules/scheduled-vpc-lambda && terraform init -backend=false && terraform validate)
cd examples/ipinfo-logger
terraform init -backend=false && terraform validate
terraform test
python3 -m unittest discover -s tests -v   # trust-store merge
```

They cover:

- Suffix format and resource names.
- Wiring: subnets, SG and VPC on the function, schedule target and role, runtime, `TARGET_URL`, a single TCP 443 egress rule and no ingress.
- The disabled-schedule toggle.
- CA packaging: the zip holds `certs/<name>.pem` containing only the PEM block, and `EXTRA_CA_CERTS_DIR` is set only when certificates are given.
- Validation failures for empty or malformed `subnet_ids`, a bad `schedule_expression`, a bad `log_retention_days`, an out-of-range `timeout`, and a non-PEM or badly named CA certificate.
