output "vpc_id" {
  value = module.vpc.vpc_id
}

output "private_subnet_ids" {
  value = module.vpc.private_subnets
}

output "public_subnet_ids" {
  value = module.vpc.public_subnets
}

output "azs" {
  value = local.azs
}

output "database_subnet_ids" {
  description = "Subnets for the DB subnet group: the private subnets plus one in every other AZ of the region"
  value       = concat(module.vpc.private_subnets, [for s in aws_subnet.database_extra : s.id])
}
