# 사용자 → ALB(443) → 앱 서버(80)
resource "aws_lb" "main" {
  name               = "catteam-alb"
  load_balancer_type = "application"
  internal           = false # 인터넷에서 접속
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id # 영역 2개의 퍼블릭 서브넷
}

# ALB가 요청을 보낼 앱 서버 묶음 (서버는 asg.tf가 자동 등록)
resource "aws_lb_target_group" "app" {
  name     = "catteam-app-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id

  health_check {
    path    = "/health"
    matcher = "200"
  }
}

# 443: 암호화된 요청을 받아 앱 서버로 전달
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.web.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# 80: 443으로 다시 접속하게 안내
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}
