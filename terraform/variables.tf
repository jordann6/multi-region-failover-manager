variable "project_name" {
  description = "Name prefix for all resources"
  type        = string
  default     = "failover-manager"
}

variable "primary_region" {
  description = "Primary region. Keep us-east-1: Route 53 health check metrics only publish to CloudWatch in us-east-1"
  type        = string
  default     = "us-east-1"
}

variable "secondary_region" {
  description = "Standby region that receives traffic and the promoted database after failover"
  type        = string
  default     = "us-west-2"
}

variable "domain_name" {
  description = "Hosted zone name for the failover records. Does not need to be registered, routing is demonstrated with route53 test-dns-answer. Optionally delegate this subdomain from a real zone to make it publicly resolvable"
  type        = string
  default     = "failover.jordandesigns.io"
}

variable "db_instance_class" {
  description = "RDS instance class for primary and replica"
  type        = string
  default     = "db.t4g.micro"
}

variable "db_name" {
  description = "Application database name"
  type        = string
  default     = "orders"
}

variable "db_username" {
  description = "Master username for the primary database"
  type        = string
  default     = "app_admin"
}

variable "notification_email" {
  description = "Email address for failover event notifications. Leave empty to skip the SNS subscription"
  type        = string
  default     = ""
}
