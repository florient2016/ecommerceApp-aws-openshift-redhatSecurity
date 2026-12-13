# RDS and Redis live in the private subnets of the cluster VPC and only accept
# connections from inside that VPC. NetworkPolicies (module 7) then decide which
# pods may use them.
resource "aws_security_group" "data" {
  name        = "${var.app_name}-data"
  description = "${var.app_name}: PostgreSQL and Redis, reachable from the ${var.cluster_name} VPC only"
  vpc_id      = data.aws_vpc.cluster.id
}

resource "aws_vpc_security_group_ingress_rule" "postgres" {
  security_group_id = aws_security_group.data.id
  description       = "PostgreSQL from the cluster VPC"
  cidr_ipv4         = data.aws_vpc.cluster.cidr_block
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
}

resource "aws_vpc_security_group_ingress_rule" "redis" {
  security_group_id = aws_security_group.data.id
  description       = "Redis (TLS) from the cluster VPC"
  cidr_ipv4         = data.aws_vpc.cluster.cidr_block
  ip_protocol       = "tcp"
  from_port         = 6379
  to_port           = 6379
}
