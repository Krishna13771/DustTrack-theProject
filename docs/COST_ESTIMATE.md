# Cost estimate (ap-south-1)

**This is an estimate, not a bill.** Unit prices were read from the AWS Price List API (`aws pricing get-products`) on 2026-12-11
for Asia Pacific (Mumbai), on-demand, USD, excluding tax ([raw output](evidence/12-cost/2026-12-11-price-list-api.txt)). The EKS
control-plane price is the published standard-support rate.

> **Added 2026-12-14: Amazon RDS for PostgreSQL, Multi-AZ db.t4g.micro** (Price List API: USD 0.042/hour + USD 0.262 per GB-month of Multi-AZ gp3)
> ≈ **USD 35.90/month** (30.66 instance + 5.24 for 20 GB) ≈ USD 0.049/hour. New total ≈ **USD 382.5/month ≈ USD 0.52/hour**. The calculator link
> below predates RDS: add row 16 to it to update the evidence.
>
> **AWS Pricing Calculator status: CREATED 2026-12-13. USD 346.61 per month** (USD 4,159.32 for 12 months, 730 h/month, excluding tax):
> [public estimate](https://calculator.aws/#/estimate?id=4d19ba1af2deaf17ffea367a922a2de82f7833e7) (the link expires after 1 year).
> Evidence: [summary](evidence/12-cost/2026-12-13-pricing-calculator-summary.png), services [page 1](evidence/12-cost/2026-12-13-pricing-calculator-services-1.jpg) and
> [page 2](evidence/12-cost/2026-12-13-pricing-calculator-services-2.jpg), [CSV](evidence/12-cost/2026-12-13-pricing-calculator-export.csv),
> [PDF](evidence/12-cost/2026-12-13-pricing-calculator-export.pdf). §A lists the settings entered and the result per service.

## A. AWS Pricing Calculator estimate

How it was created (repeat these steps to update it):

1. Open <https://calculator.aws/#/estimate> → **Create estimate**. Name the group `DustTrack UC07 dev (ap-south-1)`.
2. For each row below: **Add service** → search the service → **Configure** → Region **Asia Pacific (Mumbai)** → enter the values →
   **Save and add service**.
3. When all rows are in: **Save and share** → **Agree and continue** → copy the public link. Also **Export → CSV/PDF**.
4. Save the link in `docs/evidence/12-cost/pricing-calculator-link.txt`, the export and a screenshot of the summary in the same folder,
   and commit them.

| # | Calculator service | Settings to enter (match the deployed dev environment) | Type of cost |
| --- | --- | --- | --- |
| 1 | **Amazon EKS** | 1 cluster, 730 hours/month, standard support (no extended support); EKS Auto Mode / Hybrid nodes: 0 | fixed |
| 2 | **Amazon EC2** | Linux, **m7i-flex.large**, 2 instances, on-demand, 100 % utilisation (730 h); EBS on the same page: gp3, **50 GB per instance**, 3000 IOPS, 125 MB/s (the free baseline) | fixed |
| 3 | **Amazon EBS** (separately, for the PVCs) | gp3, 2 volumes: **5 GB** (old SQLite volume, kept) and **20 GB** (model), baseline IOPS/throughput, no snapshots | fixed |
| 16 | **Amazon RDS for PostgreSQL** (added 2026-12-14, not yet in the calculator link) | db.t4g.micro, **Multi-AZ**, 730 h; gp3 **20 GB** (Multi-AZ); backups up to 20 GB free; Performance Insights 7 days (free) | fixed |
| 4 | **Amazon EFS** | Standard storage (Regional), **1 GB**, Elastic Throughput, ~1 GB read + 1 GB written per month | usage |
| 5 | **Elastic Load Balancing** | Application Load Balancer, 1, processed bytes ~1 GB/month, ~5 new connections/s, 1 s duration, ~10 requests/s, 4 rules | fixed + usage |
| 6 | **Amazon VPC** | NAT Gateway: **1**, data processed **10 GB/month** (one rebuild pulls ~7 GB of images and model); Public IPv4 addresses: **3** in-use (NAT EIP + 2 ALB) | fixed + usage |
| 7 | **AWS WAF** | 1 Web ACL, **4 rules** (3 managed rule groups + rate limit), ~1 million requests/month | fixed + usage |
| 8 | **Amazon CloudWatch** | Logs: ~5 GB ingested/month (Container Insights + EKS control-plane + WAF + VPC flow logs), 7-day retention ≈ 1.2 GB stored; Container Insights (enhanced observability) for **2 nodes, ~6 pods**; 1 dashboard; **8 standard alarms** | usage + fixed |
| 9 | **AWS Key Management Service** | **2 customer-managed keys**, ~100 000 requests/month | fixed |
| 10 | **AWS Secrets Manager** | **1 secret**, ~50 000 API calls/month | fixed |
| 11 | **Amazon S3** | Standard, **2 GB** (Terraform state + CloudTrail logs), ~10 000 PUT, ~10 000 GET | usage |
| 12 | **Amazon ECR** | **2 GB** stored (3 images × a few versions); data transfer to EKS in the same region is free | usage |
| 13 | **AWS CloudTrail** | 1 trail, management events only (first copy is free); S3 storage counted in row 11 | ≈ 0 |
| 14 | **Amazon SNS** | ~100 e-mail notifications/month (free tier: 1 000) | ≈ 0 |
| 15 | **Amazon Cognito** | ~5 monthly active users (Lite tier free up to 10 000 MAU) | ≈ 0 |
| 16 | **Data transfer** | Out to the internet: ~5 GB/month (photos and pages served to browsers) | usage |

**Expected result:** about **USD 340-360 per month** for 730 hours, i.e. ≈ USD 0.48/hour, matching the table in §B. If the calculator
differs by more than ~10 %, recheck rows 2, 6 and 8 (the three largest after EKS).

### Calculator result (2026-12-13)

| # | Service | USD / month |
| --- | --- | --- |
| 1 | Amazon EKS | 73.00 |
| 2 | Amazon EC2 (2 nodes incl. 100 GB gp3) | 156.22 |
| 3 | Amazon EBS (5 GB + 20 GB) | 2.28 |
| 4 | Amazon EFS | 0.43 |
| 5 | Application Load Balancer | 18.62 |
| 6 | Amazon VPC (NAT gateway 41.44 + public IPv4 10.95) | 52.39 |
| 7 | AWS WAF | 9.60 |
| 8 | Amazon CloudWatch | 30.27 |
| 9 | AWS KMS | 2.30 |
| 10 | AWS Secrets Manager | 0.65 |
| 11 | Amazon S3 | 0.10 |
| 12 | Amazon ECR | 0.20 |
| 13-15 | CloudTrail, SNS, Cognito | 0.00 |
| 16 | Data transfer out | 0.55 |
| | **Total** | **346.61** |

The total is about 1 % below the ≈ USD 350 of §B, inside the expected range. Two lines could not be entered literally:

* **NAT gateway (row 6):** the form requires at least one *Regional* NAT gateway. The single zonal NAT gateway is therefore entered as
  1 Regional NAT gateway in 1 AZ, at the same price (USD 0.056/hour + 0.056/GB).
* **Container Insights (row 8):** the calculator has no field for enhanced observability. Using the per-resource averages of the
  [CloudWatch pricing page](https://aws.amazon.com/cloudwatch/pricing/) (example 18) for 1 cluster, 2 nodes, 1 namespace, 4 services,
  4 workloads and 6 pods/containers: 2,848 observations/minute ≈ 124.7 million/month × USD 0.21/million ≈ USD 26.2. It is entered as
  87 metrics × USD 0.30 = USD 26.1. Only the ~6 pods of row 8 are counted; system pods would add to it.

### Fixed, usage-dependent and one-time costs

| Kind | Items | Note |
| --- | --- | --- |
| **Fixed (billed per hour whether or not anyone uses the app)** | EKS control plane, 2 EC2 nodes, NAT gateway hours, ALB hours, 3 public IPv4 addresses, EBS volumes, WAF web ACL + rules, KMS keys, Secrets Manager secret, CloudWatch dashboard + alarms | ≈ 95 % of the total; **only `scripts/eks/down.sh` stops them** |
| **Usage-dependent** | NAT data processed, ALB LCUs, WAF requests, CloudWatch log ingestion and Container Insights metrics, EFS, S3, ECR storage, data transfer out | small at demo traffic |
| **One-time per rebuild** | ≈ 7 GB through the NAT gateway (Ollama image ≈ 3.5 GB per node + model 3.2 GB + app images) ≈ USD 0.5 | |
| **Remains after `down.sh`** | S3 state bucket (cents/month); KMS keys during the 7-day pending-deletion window are free | see [RESOURCE_CLEANUP.md](RESOURCE_CLEANUP.md) |
| **Not DustTrack-EKS but in the account** | old serverless prototype: 11 CloudWatch alarms (≈ USD 1.10/month) + 2 Secrets Manager secrets (USD 0.80/month); Lambda, API Gateway, DynamoDB on-demand, Step Functions idle ≈ 0 | delete after approval, [RESOURCE_CLEANUP.md §4](RESOURCE_CLEANUP.md#4-old-prototype-group-b-deletion-plan-for-your-approval) |

**Free Tier and credits:** m7i-flex.large is a Free Tier-eligible type, and the account is limited to such types; Free Tier usage or
promotional credits may offset part of the EC2 line. The EKS control plane, NAT gateway, ALB, public IPv4 and WAF are **not** covered by
the Free Tier. The figures here are full on-demand prices. Check *Billing → Free Tier* and *Credits* in the console for the actual
coverage.

## B. Detailed estimate from the Price List API

### Assumptions

* Region ap-south-1, 2 Availability Zones, one environment (`dev`).
* 2 × `m7i-flex.large` worker nodes (2 vCPU, 8 GiB), on-demand, Linux. The account only allows Free Tier instance types;
  usage of eligible types may be offset by Free Tier credits; the figures below are the full on-demand price.
* 1 NAT gateway (`single_nat_gateway = true`), 1 ALB, 3 public IPv4 addresses (NAT EIP + ALB in 2 AZs).
* EBS gp3: 2 × 50 GB node volumes + 5 GiB (SQLite) + 20 GiB (model) = 125 GB.
* EFS: < 1 GB of photos. ECR: ≈ 1.5 GB of images.
* Light demo traffic (< 1 LCU, < 1 million WAF requests, < 1 GB/day of logs).
* Hours: a demo day = 8 h; "always on" = 730 h/month.

### Hourly estimate while running

| Service | Unit price (source) | Quantity | USD / hour |
| --- | --- | --- | --- |
| EKS control plane | 0.10 / cluster-hour (standard support) | 1 | 0.100 |
| EC2 m7i-flex.large | 0.10075 / hour (Price List API) | 2 | 0.202 |
| NAT gateway | 0.056 / hour + 0.056 / GB processed | 1 | 0.056 + data |
| Application Load Balancer | 0.0239 / hour + 0.008 / LCU-hour | 1, ≈ 1 LCU | 0.032 |
| EBS gp3 | 0.0912 / GB-month | 125 GB | 0.016 |
| Public IPv4 | 0.005 / address-hour | 3 | 0.015 |
| AWS WAF | 5 / web ACL-month + 1 / rule-month + 0.60 / million requests | 1 ACL, 4 rules | 0.012 |
| CloudWatch | dashboard 3 / month, alarms 0.10 / month each, log ingestion per GB, Container Insights metrics | 1 + 8 alarms + logs | ≈ 0.04 |
| KMS | 1 / key-month | 2 keys | 0.003 |
| Secrets Manager | 0.40 / secret-month | 1 | 0.001 |
| EFS, ECR storage, CloudTrail (first trail of management events free) + S3, Cognito (free tier MAU) | small | | < 0.005 |
| Amazon RDS PostgreSQL (added 2026-12-14) | db.t4g.micro Multi-AZ + 20 GB gp3 | 0.042 + 0.0072 | 0.049 |
| **Total** | | | **≈ 0.52** |

| Period | Estimate |
| --- | --- |
| One demo day (8 h) | ≈ USD 4 |
| 24 hours | ≈ USD 11.5 |
| 30 days always on (730 h) | ≈ USD 350 |
| One-off on each rebuild: Ollama image (≈ 3.5 GB per node) + model (3.2 GB) + app images through the NAT gateway | ≈ USD 0.5 |
| After `scripts/eks/down.sh` | ≈ USD 0 (S3 state bucket: a few cents/month) |

The largest items are the two nodes (42 %), the EKS control plane (21 %) and the NAT gateway (12 %).

## Costs while the application is idle

An idle cluster costs the same as a busy one: the control plane, nodes, NAT gateway, ALB, public IPv4 addresses, EBS volumes,
WAF web ACL and KMS keys are billed per hour or month, regardless of traffic. **Only destroying the stack stops the charges.**

## Right-sizing decisions

| Decision | Why |
| --- | --- |
| 2 × m7i-flex.large instead of larger nodes | largest Free Tier eligible type; Ollama needs ≈ 5 GiB of RAM for the 3B model, so 8 GiB nodes are the minimum |
| Single NAT gateway | saves ≈ USD 41/month; trade-off: an AZ outage of that AZ stops outbound traffic (accepted for dev) |
| CPU inference, no GPU | a g4dn.xlarge (not allowed on this account) would cost ≈ 0.6 USD/hour more; the slow inference is documented |
| HPA min 2 / max 6 (frontend), 2 / 4 (AI) | capacity follows load instead of being provisioned for the peak |
| 7-day log retention, 30-day CloudTrail lifecycle | limits storage cost |
| ECR lifecycle policy | old images are expired automatically |
| ResourceQuota + LimitRange | a runaway Deployment cannot claim more than the nodes can give |

## Cheaper alternatives (not used, with trade-offs)

| Alternative | Saving | Trade-off |
| --- | --- | --- |
| VPC endpoints for ECR/S3 instead of NAT for image pulls | NAT data charges | interface endpoints cost ≈ 0.01 USD/hour each × AZ; pays off only with heavy pulls |
| Spot node group | up to ≈ 60-70 % on EC2 | interruptions; Ollama's model reload takes minutes |
| Fargate for the frontend | no idle node capacity | no DaemonSets, slower start, more per-vCPU cost |
| Run only during the demo (current practice) | everything outside demo hours | ≈ 45-50 min rebuild before each demo |

## Guard-rails and hygiene

* **AWS Budget** `dusttrack-dev-monthly`: USD 50/month, e-mail at 50 %, 80 %, 100 % actual and 100 % forecast (`infra/eks/modules/governance`).
* **Tags** on every Terraform resource through `default_tags`: `Project=dusttrack`, `Environment=dev`, `Owner`, `UseCase=UC07`,
  `ManagedBy=terraform`, `Repository`. The ALB gets `Project`, `UseCase`, `ManagedBy` from the Ingress annotation. Use the tags
  in Cost Explorer (activate them as cost allocation tags once).
* **Cleanup:** `scripts/eks/down.sh` deletes the app first (so controllers remove the ALB and EBS volumes), runs `terraform destroy`
  and writes a leftover check to `docs/evidence/13-cleanup/`. The previous run destroyed 152 resources
  ([evidence](evidence/13-cleanup/2026-12-11-first-build-cleanup-105224.txt)).
