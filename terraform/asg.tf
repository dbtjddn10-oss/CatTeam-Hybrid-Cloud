# 웹(앱) 서버: 항상 2대, 웜 풀에 꺼 둔 예비 1대

# 1. 시작 템플릿: 앱 서버의 주문서
resource "aws_launch_template" "app" {
  name                   = "catteam-app-lt"
  image_id               = var.app_ami_id # 앱이 이미 설치된 AMI
  instance_type          = "t3.micro"
  key_name               = "ec2-key-seoul"
  vpc_security_group_ids = [aws_security_group.app.id]

  metadata_options {
    http_tokens = "required"
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "catteam-app" }
  }

  # 켜질 때마다 DB 접속 정보를 파일로 적는다 (AMI에는 비밀번호를 넣지 않음)
  user_data = base64encode(<<-EOF
    #cloud-boothook
    #!/bin/bash
    umask 077
    mkdir -p /etc/catteam
    cat > /etc/catteam/app.env <<'ENV'
    DB_HOST='${aws_db_instance.main.address}'
    DB_NAME='appdb'
    DB_USER='appuser'
    DB_PASSWORD='${var.app_db_password}'
    ENV
  EOF
  )
}

# 2. ASG: 앱 서버 수를 지킨다
resource "aws_autoscaling_group" "app" {
  name                = "catteam-app-asg"
  min_size            = 2
  max_size            = 4
  desired_capacity    = 2
  vpc_zone_identifier = [aws_subnet.private[0].id, aws_subnet.private[1].id]

  target_group_arns         = [aws_lb_target_group.app.arn] # ALB에 자동 등록
  health_check_type         = "ELB"                         # ALB가 이상하다고 하면 교체
  health_check_grace_period = 120                           # 켜진 뒤 2분은 기다려 줌

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  # 꺼 둔 예비 서버: 켜진 2대 + 예비 1대 = 3대까지 준비
  warm_pool {
    pool_state                  = "Stopped"
    min_size                    = 1
    max_group_prepared_capacity = 3
  }

  # AMI를 바꾸고 apply하면 서버를 차례로 교체
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
    }
  }
}
