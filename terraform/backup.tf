# 백업 서버: 매일 03:00에 1대를 만들고, 04:30에 지운다
# 영역 하나가 고장 나면 ASG가 다른 영역에 만든다
# 이관 전에는 사내 DB를, 이관 후에는 RDS를 백업한다 (backup_source로 전환)

locals {
  backup_db = var.backup_source == "onprem" ? var.onprem_db : {
    host = aws_db_instance.main.address
    name = "appdb"
    user = "dbadmin"
  }
}

# 1. 보안 그룹
resource "aws_security_group" "backup" {
  name   = "catteam-backup-sg"
  vpc_id = aws_vpc.main.id
}

resource "aws_vpc_security_group_egress_rule" "backup_all" {
  security_group_id = aws_security_group.backup.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "backup_ssh" {
  security_group_id            = aws_security_group.backup.id
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.router.id
}

resource "aws_vpc_security_group_ingress_rule" "backup_ping" {
  security_group_id            = aws_security_group.backup.id
  ip_protocol                  = "icmp"
  from_port                    = -1
  to_port                      = -1
  referenced_security_group_id = aws_security_group.router.id
}

resource "aws_vpc_security_group_ingress_rule" "db_from_backup" {
  security_group_id            = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = aws_security_group.backup.id
}

# 2. 백업 버킷만 쓸 수 있는 Role
resource "aws_iam_role" "backup" {
  name = "catteam-backup-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "backup_s3" {
  name = "backup-s3"
  role = aws_iam_role.backup.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject"]
        Resource = "${aws_s3_bucket.backup.arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = aws_s3_bucket.backup.arn
      }
    ]
  })
}

resource "aws_iam_instance_profile" "backup" {
  name = "catteam-backup-profile"
  role = aws_iam_role.backup.name
}

# 3. 시작 템플릿: ASG가 서버를 만들 때 쓰는 설계도
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_launch_template" "backup" {
  name                   = "catteam-backup-lt"
  image_id               = data.aws_ssm_parameter.al2023.value
  instance_type          = "t3.micro"
  key_name               = "ec2-key-seoul"
  vpc_security_group_ids = [aws_security_group.backup.id]

  iam_instance_profile {
    name = aws_iam_instance_profile.backup.name
  }

  metadata_options {
    http_tokens = "required"
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "catteam-backup" }
  }

  # 켜지면 바로 설치하고 백업한다
  user_data = base64encode(<<-EOF
    #!/bin/bash
    for i in 1 2 3; do
      dnf install -y postgresql16 && break
      sleep 30
    done

    # DB 비밀번호 2개: RDS, 사내 DB
    cat > /root/.pgpass <<'PGPASS'
    ${aws_db_instance.main.address}:${local.db_port}:*:dbadmin:${var.db_password}
    ${var.onprem_db.host}:${local.db_port}:*:${var.onprem_db.user}:${var.onprem_db_password}
    PGPASS
    chmod 600 /root/.pgpass

    cat > /usr/local/bin/db-backup.sh <<'SCRIPT'
    #!/bin/bash
    set -euo pipefail
    export PGPASSFILE=/root/.pgpass
    export AWS_DEFAULT_REGION=ap-northeast-2
    export PGCONNECT_TIMEOUT=15
    FILE=appdb-$(TZ=Asia/Seoul date +%Y%m%d-%H%M%S)-${var.backup_source}.dump
    trap 'rm -f /var/tmp/$FILE' EXIT
    timeout 15m pg_dump -h ${local.backup_db.host} -p ${local.db_port} -U ${local.backup_db.user} -Fc -f /var/tmp/$FILE ${local.backup_db.name}
    pg_restore -l /var/tmp/$FILE > /dev/null
    aws s3 cp /var/tmp/$FILE s3://${aws_s3_bucket.backup.bucket}/daily/$FILE
    SCRIPT
    chmod 700 /usr/local/bin/db-backup.sh

    # 복구: db-restore.sh <S3 파일 경로> <새 DB 이름>  → RDS에 새 DB를 만들어 복구
    cat > /usr/local/bin/db-restore.sh <<'SCRIPT'
    #!/bin/bash
    set -euo pipefail
    [ $# -eq 2 ] || { echo "사용법: db-restore.sh daily/파일.dump 새DB이름"; exit 1; }
    export PGPASSFILE=/root/.pgpass
    export AWS_DEFAULT_REGION=ap-northeast-2
    export PGHOST=${aws_db_instance.main.address} PGPORT=${local.db_port} PGUSER=dbadmin
    aws s3 cp "s3://${aws_s3_bucket.backup.bucket}/$1" /var/tmp/restore.dump
    createdb "$2"
    pg_restore --no-owner --no-privileges -d "$2" /var/tmp/restore.dump
    rm -f /var/tmp/restore.dump
    SCRIPT
    chmod 700 /usr/local/bin/db-restore.sh

    # 실패하면 2분 쉬고 5번까지 시도 (RDS 전환을 기다리기 위해)
    for i in 1 2 3 4 5; do
      /usr/local/bin/db-backup.sh && break
      sleep 120
    done
  EOF
  )
}

# 4. ASG: 평소 0대, 두 영역 중 살아 있는 곳에 만든다
resource "aws_autoscaling_group" "backup" {
  name                = "catteam-backup-asg"
  min_size            = 0
  max_size            = 1
  desired_capacity    = 0
  vpc_zone_identifier = [aws_subnet.private[0].id, aws_subnet.private[1].id]

  launch_template {
    id      = aws_launch_template.backup.id
    version = aws_launch_template.backup.latest_version
  }

  lifecycle {
    ignore_changes = [desired_capacity] # 예약이 바꾼 숫자를 apply가 되돌리지 않게
  }

  depends_on = [aws_vpc_endpoint.s3, aws_route_table_association.private]
}

resource "aws_autoscaling_schedule" "backup_start" {
  scheduled_action_name  = "backup-start"
  autoscaling_group_name = aws_autoscaling_group.backup.name
  recurrence             = "0 3 * * *"
  time_zone              = "Asia/Seoul"
  min_size               = 0
  max_size               = 1
  desired_capacity       = 1
}

resource "aws_autoscaling_schedule" "backup_stop" {
  scheduled_action_name  = "backup-stop"
  autoscaling_group_name = aws_autoscaling_group.backup.name
  recurrence             = "30 4 * * *"
  time_zone              = "Asia/Seoul"
  min_size               = 0
  max_size               = 1
  desired_capacity       = 0
}

# 5. 30일 지난 백업 지우기
resource "aws_s3_bucket_lifecycle_configuration" "backup" {
  bucket     = aws_s3_bucket.backup.id
  depends_on = [aws_s3_bucket_versioning.backup]

  rule {
    id     = "expire-30-days"
    status = "Enabled"
    filter {}

    expiration {
      days = 30
    }
    noncurrent_version_expiration {
      noncurrent_days = 7
    }
  }
}