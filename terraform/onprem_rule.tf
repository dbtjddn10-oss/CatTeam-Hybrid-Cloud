# 사내와 통신하기 위한 보안 그룹 규칙
# 양쪽 Tailscale의 SNAT을 끄면, AWS에는 중계 서버가 아니라 사내 서버의 실제 IP로 보인다

# 백업 서버 → 중계 서버 → 사내 DB (백업 서버만 허용, 웹 서버는 계속 차단)
resource "aws_vpc_security_group_ingress_rule" "router_db_from_backup" {
  security_group_id            = aws_security_group.router.id
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = aws_security_group.backup.id
}

# 사내 DB → RDS (역방향 복제)
resource "aws_vpc_security_group_ingress_rule" "db_from_onprem" {
  security_group_id = aws_security_group.db.id
  ip_protocol       = "tcp"
  from_port         = local.db_port
  to_port           = local.db_port
  cidr_ipv4         = "${var.onprem_db.host}/32"
}

# 사내 → 앱 서버, 백업 서버 ping (통신 테스트)
resource "aws_vpc_security_group_ingress_rule" "ping_from_onprem" {
  for_each = {
    app    = aws_security_group.app.id
    backup = aws_security_group.backup.id
  }
  security_group_id = each.value
  ip_protocol       = "icmp"
  from_port         = -1
  to_port           = -1
  cidr_ipv4         = "172.16.10.0/24"
}