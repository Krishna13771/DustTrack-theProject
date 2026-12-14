# VPC across var.az_count Availability Zones.
#   public subnets  (/24) : internet-facing ALB, NAT gateway
#   private subnets (/20) : EKS worker nodes and pods (no public IPs)
# Subnet tags let the AWS Load Balancer Controller discover where to place load balancers.

data "aws_availability_zones" "available" {
  #checkov:skip=CKV_AWS_394:Only the first var.az_count zones are used (slice below), so new AZs do not change the result.
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)
}

module "vpc" {
  #checkov:skip=CKV_TF_1:Registry module pinned to an exact version; the registry does not serve commit hashes.
  source  = "terraform-aws-modules/vpc/aws"
  version = "5.21.0"

  name = var.name
  cidr = var.vpc_cidr
  azs  = local.azs

  private_subnets = [for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, 4, i)]       # 10.40.0.0/20, 10.40.16.0/20
  public_subnets  = [for i in range(var.az_count) : cidrsubnet(var.vpc_cidr, 8, 200 + i)] # 10.40.200.0/24, ...

  enable_nat_gateway     = true
  single_nat_gateway     = var.single_nat_gateway
  one_nat_gateway_per_az = !var.single_nat_gateway
  enable_dns_hostnames   = true
  enable_dns_support     = true

  map_public_ip_on_launch = false

  # Lock down the default security group (no rules).
  manage_default_security_group  = true
  default_security_group_ingress = []
  default_security_group_egress  = []

  # VPC flow logs -> CloudWatch Logs (security auditing), short retention for cost.
  enable_flow_log                                 = true
  create_flow_log_cloudwatch_log_group            = true
  create_flow_log_cloudwatch_iam_role             = true
  flow_log_max_aggregation_interval               = 60
  flow_log_cloudwatch_log_group_retention_in_days = 7

  public_subnet_tags = {
    "kubernetes.io/role/elb"                    = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"           = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
}

# Extra private subnets for RDS only, in the Availability Zones the cluster does not use. AWS sometimes
# has no capacity for a small Multi-AZ instance in one AZ (InvalidVPCNetworkStateFault); with every AZ
# of the region in the DB subnet group RDS can choose two that have. No route to the internet: they stay
# on the VPC's main route table (local traffic only). No load balancer tags, so no ALB is placed here.
resource "aws_subnet" "database_extra" {
  for_each = { for i, az in data.aws_availability_zones.available.names : az => i if i >= var.az_count }

  vpc_id            = module.vpc.vpc_id
  availability_zone = each.key
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 210 + each.value) # 10.40.212.0/24, ...

  tags = { Name = "${var.name}-database-${each.key}" }
}
