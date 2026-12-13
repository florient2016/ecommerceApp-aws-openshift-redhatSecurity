variable "app_name" {
  description = "Application name, used as prefix of every resource and in the Application tag."
  type        = string
  default     = "nimba"
}

variable "owner" {
  description = "Owner tag value."
  type        = string
}

variable "aws_region" {
  description = "Region of the state bucket (the region of the cluster)."
  type        = string
}

variable "force_destroy" {
  description = "Allow terraform destroy to remove a non-empty state bucket (all versions)."
  type        = bool
  default     = true
}
