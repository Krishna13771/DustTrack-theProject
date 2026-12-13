# Amazon RDS for PostgreSQL: the application database (replaces SQLite on an EBS volume, so the
# backend can run several replicas). Multi-AZ: a synchronous standby in a second AZ with automatic
# failover. Private subnets only, reachable on 5432 from the EKS worker nodes only, TLS enforced.
#
# Credentials:
#   - master user: password generated, stored and rotated by RDS in Secrets Manager
#     (manage_master_user_password). Used only by the db-setup Job to create the app role.
#   - app user "dusttrack_app": password generated here, delivered in the app secret; owns only
#     the "dusttrack" database (no rds_superuser).
#
# Encryption uses the AWS-managed key aws/rds (not the project key): a final snapshot taken by the
# Destroy workflow must stay restorable after the project key is deleted with the platform.

resource "aws_db_subnet_group" "this" {
  name        = var.name
  description = "Private subnets of ${var.name}"
  subnet_ids  = var.private_subnet_ids
}

resource "aws_security_group" "db" {
  name        = "${var.name}-rds"
  description = "PostgreSQL from EKS worker nodes only"
  vpc_id      = var.vpc_id

  tags = { Name = "${var.name}-rds" }
}

resource "aws_vpc_security_group_ingress_rule" "postgres_from_nodes" {
  security_group_id            = aws_security_group.db.id
  description                  = "PostgreSQL from EKS nodes (pods use the node security group)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = var.node_security_group_id
}

resource "aws_db_parameter_group" "this" {
  name        = "${var.name}-postgres18"
  family      = "postgres18"
  description = "${var.name}: TLS only, slow-query and connection logging"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
  parameter {
    name  = "log_min_duration_statement"
    value = "500" # ms
  }
  parameter {
    name  = "log_connections"
    value = "all" # PostgreSQL 18: a list of stages (receipt, authentication, authorization, setup_durations) or "all"; no longer 0/1
  }
  parameter {
    name  = "log_disconnections"
    value = "1"
  }
  parameter {
    name  = "log_statement"
    value = "ddl"
  }
}

# Enhanced Monitoring (OS metrics every 60 s).
data "aws_iam_policy_document" "monitoring_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "monitoring" {
  name               = "${var.name}-rds-monitoring"
  assume_role_policy = data.aws_iam_policy_document.monitoring_trust.json
}

resource "aws_iam_role_policy_attachment" "monitoring" {
  role       = aws_iam_role.monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

resource "aws_db_instance" "this" {
  #checkov:skip=CKV_AWS_293:Deletion protection off on purpose: the approved Destroy workflow must remove the demo platform (it offers a final snapshot first).
  #checkov:skip=CKV_AWS_354:Performance Insights uses the instance's aws/rds key like the storage (see the header); it holds 7 days of query metrics only, no table data.
  #checkov:skip=CKV2_AWS_30:Query logging: slow statements (>500 ms), DDL, connections and disconnections are logged (parameter group); full statement logging would log application data.
  identifier     = var.name
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class
  multi_az       = var.multi_az

  username                            = "dusttrack_admin"
  manage_master_user_password         = true # RDS generates, stores (Secrets Manager) and rotates it
  iam_database_authentication_enabled = true

  allocated_storage     = var.allocated_storage_gb
  max_allocated_storage = var.max_allocated_storage_gb
  storage_type          = "gp3"
  storage_encrypted     = true # aws/rds key (see the header)

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.db.id]
  parameter_group_name   = aws_db_parameter_group.this.name
  publicly_accessible    = false
  port                   = 5432

  backup_retention_period  = var.backup_retention_days
  backup_window            = "20:00-20:30" # UTC = 01:30-02:00 IST
  maintenance_window       = "sun:21:00-sun:21:30"
  copy_tags_to_snapshot    = true
  delete_automated_backups = true
  deletion_protection      = false
  skip_final_snapshot      = true # the Destroy workflow takes the (optional) final snapshot itself
  snapshot_identifier      = var.restore_snapshot_identifier != "" ? var.restore_snapshot_identifier : null

  auto_minor_version_upgrade      = true
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
  monitoring_interval             = 60
  monitoring_role_arn             = aws_iam_role.monitoring.arn
  performance_insights_enabled    = true # 7 days retention: free tier

  lifecycle {
    # Restoring is a create-time choice; never replace the running database because of it.
    ignore_changes = [snapshot_identifier]
  }

  tags = { Name = var.name }
}

# ------------------------------------------------------------------ alarms (same SNS topic as the platform)
resource "aws_cloudwatch_metric_alarm" "cpu" {
  alarm_name          = "${var.name}-rds-cpu-high"
  alarm_description   = "RDS CPU above 80 % for 10 minutes"
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.this.identifier }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [var.alarm_topic_arn]
  ok_actions          = [var.alarm_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "storage" {
  alarm_name          = "${var.name}-rds-free-storage-low"
  alarm_description   = "RDS free storage below 2 GiB"
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.this.identifier }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 2147483648
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [var.alarm_topic_arn]
  ok_actions          = [var.alarm_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "connections" {
  alarm_name          = "${var.name}-rds-connections-high"
  alarm_description   = "RDS connections above 60 (db.t4g.micro allows about 80)"
  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  dimensions          = { DBInstanceIdentifier = aws_db_instance.this.identifier }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 60
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [var.alarm_topic_arn]
  ok_actions          = [var.alarm_topic_arn]
}
