locals {
  db_port       = 5432
  web_port      = 80
  private_cidrs = toset(["10.0.3.0/24", "10.0.4.0/24", "10.0.5.0/24", "10.0.6.0/24"])
}

# 1. 보안 그룹 4개
resource "aws_security_group" "router" {
  name   = "catteam-router-sg"
  vpc_id = aws_vpc.main.id
}

resource "aws_security_group" "alb" {
  name   = "catteam-alb-sg"
  vpc_id = aws_vpc.main.id
}

resource "aws_security_group" "app" {
  name   = "catteam-app-sg"
  vpc_id = aws_vpc.main.id
}

resource "aws_security_group" "db" {
  name   = "catteam-db-sg"
  vpc_id = aws_vpc.main.id
}

# 2. 아웃바운드: 4개 모두 허용
resource "aws_vpc_security_group_egress_rule" "all" {
  for_each = {
    router = aws_security_group.router.id
    alb    = aws_security_group.alb.id
    app    = aws_security_group.app.id
    db     = aws_security_group.db.id
  }
  security_group_id = each.value
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# 3. 중계 서버: 프라이빗에서 사내로 가는 DB 연결, ping
resource "aws_vpc_security_group_ingress_rule" "router_db" {
  for_each = toset(["10.0.5.0/24", "10.0.6.0/24"])
  security_group_id = aws_security_group.router.id
  ip_protocol       = "tcp"
  from_port         = local.db_port
  to_port           = local.db_port
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "router_ping" {
  for_each          = local.private_cidrs
  security_group_id = aws_security_group.router.id
  ip_protocol       = "icmp"
  from_port         = -1
  to_port           = -1
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# 5. 앱: ALB에서 웹, 중계 서버에서 SSH와 ping
resource "aws_vpc_security_group_ingress_rule" "app_web" {
  security_group_id            = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = local.web_port
  to_port                      = local.web_port
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_ingress_rule" "app_ssh" {
  security_group_id            = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.router.id
}

resource "aws_vpc_security_group_ingress_rule" "app_ping" {
  security_group_id            = aws_security_group.app.id
  ip_protocol                  = "icmp"
  from_port                    = -1
  to_port                      = -1
  referenced_security_group_id = aws_security_group.router.id
}

# 6. DB: 앱과 중계 서버에서 DB 포트
resource "aws_vpc_security_group_ingress_rule" "db" {
  for_each = {
    app    = aws_security_group.app.id
    router = aws_security_group.router.id
  }
  security_group_id            = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = each.value
}