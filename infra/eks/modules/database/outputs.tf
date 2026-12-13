output "identifier" {
  value = aws_db_instance.this.identifier
}

output "address" {
  description = "Endpoint host name (private)"
  value       = aws_db_instance.this.address
}

output "port" {
  value = aws_db_instance.this.port
}

output "master_secret_arn" {
  description = "Secrets Manager secret with the RDS-managed master credentials (username/password)"
  value       = aws_db_instance.this.master_user_secret[0].secret_arn
}
