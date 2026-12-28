# 중계 서버 자동 전환: 1번이 고장 나면 CloudWatch 경보 → Lambda가 2번을 켜고 경로를 바꾼다
#
# 순서: 1번 상태 검사 실패(또는 꺼짐) → 경보 → Lambda
#       → 1번 중지 → 2번 켜기 → 사내행 경로를 2번으로 변경 → 메일

locals {
  router_1 = aws_instance.subnet_router[0]
  router_2 = aws_instance.subnet_router[1]
}

# 1. Lambda가 쓸 Role: 중계 서버 2대 켜고 끄기, 사내행 경로 바꾸기, 알림 보내기만
resource "aws_iam_role" "router_failover" {
  name = "catteam-router-failover-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "router_failover_logs" {
  role       = aws_iam_role.router_failover.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "router_failover" {
  name = "switch-router"
  role = aws_iam_role.router_failover.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ec2:StartInstances", "ec2:StopInstances"]
        Resource = [local.router_1.arn, local.router_2.arn]
      },
      {
        Effect   = "Allow"
        Action   = "ec2:ReplaceRoute"
        Resource = aws_route_table.private_rt.arn
      },
      {
        # 조회 권한은 AWS가 자원을 지정하지 못하게 되어 있어 "*"로 둔다
        Effect   = "Allow"
        Action   = ["ec2:DescribeInstances", "ec2:DescribeInstanceStatus", "ec2:DescribeRouteTables"]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = aws_sns_topic.backup_alert.arn
      }
    ]
  })
}

# 2. Lambda: 전환하기
data "archive_file" "router_failover" {
  type        = "zip"
  output_path = "${path.module}/router_failover.zip"

  source {
    filename = "index.py"
    content  = <<-PY
      import os
      import time

      import boto3

      ec2 = boto3.client("ec2")
      sns = boto3.client("sns")

      ROUTER_1 = {"name": "aws-router-1", "id": os.environ["ROUTER_1_ID"], "eni": os.environ["ROUTER_1_ENI"]}
      ROUTER_2 = {"name": "aws-router-2", "id": os.environ["ROUTER_2_ID"], "eni": os.environ["ROUTER_2_ENI"]}
      ROUTE_TABLE_ID = os.environ["ROUTE_TABLE_ID"]
      ONPREM_CIDR = os.environ["ONPREM_CIDR"]


      def notify(subject, message):
          print(subject, message)
          try:
              sns.publish(TopicArn=os.environ["TOPIC_ARN"], Subject=subject, Message=message)
          except Exception as error:  # 메일이 안 가도 전환은 계속한다
              print("메일 실패", error)


      def state(router):
          result = ec2.describe_instances(InstanceIds=[router["id"]])
          return result["Reservations"][0]["Instances"][0]["State"]["Name"]


      def healthy(router):
          result = ec2.describe_instance_status(InstanceIds=[router["id"]], IncludeAllInstances=True)
          status = result["InstanceStatuses"][0]
          return (
              status["InstanceState"]["Name"] == "running"
              and status["InstanceStatus"]["Status"] == "ok"
              and status["SystemStatus"]["Status"] == "ok"
          )


      def route_eni():
          table = ec2.describe_route_tables(RouteTableIds=[ROUTE_TABLE_ID])["RouteTables"][0]
          for route in table["Routes"]:
              if route.get("DestinationCidrBlock") == ONPREM_CIDR:
                  return route.get("NetworkInterfaceId")


      def wait(check, seconds):
          end = time.time() + seconds
          while time.time() < end:
              if check():
                  return True
              time.sleep(5)
          return False


      def start(router):
          # 꺼지는 중에는 켤 수 없으므로 다 꺼질 때까지 기다린다
          if state(router) == "stopping":
              wait(lambda: state(router) == "stopped", 90)
          if state(router) == "stopped":
              ec2.start_instances(InstanceIds=[router["id"]])
          if not wait(lambda: state(router) == "running", 90):
              raise RuntimeError(f"{router['name']}이 켜지지 않았습니다")


      def point_route_to(router):
          if route_eni() != router["eni"]:
              ec2.replace_route(
                  RouteTableId=ROUTE_TABLE_ID,
                  DestinationCidrBlock=ONPREM_CIDR,
                  NetworkInterfaceId=router["eni"],
              )


      def failover():
          if route_eni() == ROUTER_2["eni"] and state(ROUTER_2) == "running":
              print("이미 2번을 쓰고 있음")
              return "already-switched"
          if healthy(ROUTER_1):
              print("1번이 정상이라 전환하지 않음")
              return "router-1-healthy"

          # 두 대가 함께 켜지면 가는 길과 오는 길이 달라지므로 1번을 먼저 끈다
          if state(ROUTER_1) in ("pending", "running"):
              try:
                  ec2.stop_instances(InstanceIds=[ROUTER_1["id"]])
              except Exception as error:
                  print("1번 중지 실패, 전환은 계속함", error)
          start(ROUTER_2)
          point_route_to(ROUTER_2)
          notify(
              "[catteam] Router failover: 1 -> 2",
              "중계 서버 1번이 고장 나서 2번으로 전환했습니다.\n"
              "2번의 Tailscale이 연결되는 데 1~2분 더 걸릴 수 있습니다.\n"
              "1번을 고친 뒤 failback을 실행하면 되돌아갑니다.",
          )
          return "switched-to-2"


      def failback():
          start(ROUTER_1)
          if not wait(lambda: healthy(ROUTER_1), 420):
              raise RuntimeError("1번이 아직 정상이 아니라 2번을 계속 사용합니다")
          point_route_to(ROUTER_1)
          ec2.stop_instances(InstanceIds=[ROUTER_2["id"]])
          notify("[catteam] Router failback: 2 -> 1", "중계 서버를 1번으로 되돌리고 2번을 중지했습니다.")
          return "switched-to-1"


      def handler(event, context):
          action = failback if event.get("action") == "failback" else failover
          try:
              return action()
          except Exception as error:
              notify("[catteam] Router switch FAILED", f"중계 서버 전환 실패, 직접 확인하세요: {error}")
              raise
    PY
  }
}

resource "aws_lambda_function" "router_failover" {
  function_name    = "catteam-router-failover"
  role             = aws_iam_role.router_failover.arn
  runtime          = "python3.13"
  handler          = "index.handler"
  timeout          = 600
  filename         = data.archive_file.router_failover.output_path
  source_code_hash = data.archive_file.router_failover.output_base64sha256

  environment {
    variables = {
      ROUTER_1_ID    = local.router_1.id
      ROUTER_1_ENI   = local.router_1.primary_network_interface_id
      ROUTER_2_ID    = local.router_2.id
      ROUTER_2_ENI   = local.router_2.primary_network_interface_id
      ROUTE_TABLE_ID = aws_route_table.private_rt.id
      ONPREM_CIDR    = "172.16.10.0/24"
      TOPIC_ARN      = aws_sns_topic.backup_alert.arn
    }
  }
}

# 3. CloudWatch: 1번의 상태 검사를 1분마다 보고, 2번 연속 실패하면 Lambda를 부른다
resource "aws_cloudwatch_metric_alarm" "router_1_down" {
  alarm_name          = "catteam-router-1-down"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed"
  dimensions          = { InstanceId = local.router_1.id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "breaching" # 서버가 꺼지면 값이 안 오므로, 값이 없는 것도 고장으로 본다
  alarm_actions       = [aws_lambda_function.router_failover.arn]

  depends_on = [aws_lambda_permission.router_alarm]
}

resource "aws_lambda_permission" "router_alarm" {
  statement_id   = "AllowCloudWatchAlarm"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.router_failover.function_name
  principal      = "lambda.alarms.cloudwatch.amazonaws.com"
  source_account = data.aws_caller_identity.failover.account_id
  source_arn     = "arn:aws:cloudwatch:ap-northeast-2:${data.aws_caller_identity.failover.account_id}:alarm:catteam-router-1-down"
}

data "aws_caller_identity" "failover" {}
