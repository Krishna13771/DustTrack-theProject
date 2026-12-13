variable "name" {
  description = "Name prefix and DB instance identifier, e.g. dusttrack-dev"
  type        = string
}

variable "vpc_id" {
  description = "VPC of the cluster"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnets (one per AZ) for the DB subnet group"
  type        = list(string)
}

variable "node_security_group_id" {
  description = "Security group of the EKS worker nodes (the only allowed clients)"
  type        = string
}

variable "alarm_topic_arn" {
  description = "SNS topic for the RDS alarms"
  type        = string
}

variable "engine_version" {
  description = "PostgreSQL major version (minor versions are upgraded automatically)"
  type        = string
  default     = "18"
}

variable "instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t4g.micro"
}

variable "multi_az" {
  description = "Synchronous standby in a second AZ with automatic failover"
  type        = bool
  default     = true
}

variable "allocated_storage_gb" {
  description = "Initial gp3 storage"
  type        = number
  default     = 20
}

variable "max_allocated_storage_gb" {
  description = "Storage autoscaling ceiling"
  type        = number
  default     = 50
}

variable "backup_retention_days" {
  description = "Automated backups (point-in-time recovery window)"
  type        = number
  default     = 7
}

variable "restore_snapshot_identifier" {
  description = "Create the database from this snapshot (e.g. a final snapshot kept by Destroy); empty = new database"
  type        = string
  default     = ""
}
