variable "app_name" {
  description = "Prefix of every resource."
  type        = string
  default     = "nimba"
}

variable "owner" {
  description = "Owner tag value."
  type        = string
}

variable "aws_region" {
  description = "Region of the ROSA cluster."
  type        = string
}

variable "cluster_name" {
  description = "Name of the existing ROSA HCP cluster (only used in descriptions)."
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnets of the cluster (from rosa describe cluster). RDS and Redis are placed there."
  type        = list(string)
}

variable "oidc_endpoint" {
  description = "OIDC issuer of the cluster, without https:// (rosa describe cluster -o json | jq .aws.sts.oidc_endpoint_url)."
  type        = string
}

variable "environments" {
  description = "Application environments, one namespace each on the cluster."
  type        = list(string)
  default     = ["dev", "uat", "prod"]
}

variable "services" {
  description = "Microservices, one ECR repository each."
  type        = list(string)
  default     = ["frontend", "catalog", "cart", "orders", "payment"]
}

variable "db_instance_class" {
  description = "RDS instance class. db.t4g.micro is enough for the lab."
  type        = string
  default     = "db.t4g.micro"
}

variable "redis_node_type" {
  description = "ElastiCache node type."
  type        = string
  default     = "cache.t4g.micro"
}

variable "secret_recovery_days" {
  description = "Days a deleted secret can be restored. 0 = immediate deletion (lab teardown)."
  type        = number
  default     = 0
}

variable "extra_subnet_cidr" {
  description = "Only for a single-AZ cluster: a free CIDR of the VPC (a /28 is enough) for a second subnet in another AZ, because an RDS subnet group needs two Availability Zones. No route table: it only carries the subnet group."
  type        = string
  default     = ""
}
