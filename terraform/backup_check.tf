# 백업 확인: 매일 05:00에 Lambda가 오늘 파일을 확인하고, 문제가 있으면 이메일을 보낸다

# 1. SNS: 이메일 보내기
resource "aws_sns_topic" "backup_alert" {
  name = "catteam-backup-alert"
}

resource "aws_sns_topic_subscription" "backup_email" {
  topic_arn = aws_sns_topic.backup_alert.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# 2. Lambda가 쓸 Role: 백업 목록 보기, 알림 보내기만
resource "aws_iam_role" "backup_check" {
  name = "catteam-backup-check-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "backup_check_logs" {
  role       = aws_iam_role.backup_check.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "backup_check" {
  name = "check-and-alert"
  role = aws_iam_role.backup_check.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = aws_s3_bucket.backup.arn
      },
      {
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = aws_sns_topic.backup_alert.arn
      }
    ]
  })
}

# 3. Lambda: 오늘 파일이 있는지 확인
data "archive_file" "backup_check" {
  type        = "zip"
  output_path = "${path.module}/backup_check.zip"

  source {
    filename = "index.py"
    content  = <<-PY
      import os
      from datetime import datetime, timedelta, timezone

      import boto3

      KST = timezone(timedelta(hours=9))
      MIN_BYTES = 500  # 이보다 작으면 잘못된 백업으로 봄


      def handler(event, context):
          today = datetime.now(KST).strftime("%Y%m%d")
          try:
              result = boto3.client("s3").list_objects_v2(
                  Bucket=os.environ["BUCKET"], Prefix=f"daily/appdb-{today}"
              )
              files = [f for f in result.get("Contents", []) if f["Size"] >= MIN_BYTES]
              if files:
                  print("OK", files[-1]["Key"])
                  return
              reason = "오늘 백업 파일이 없거나 너무 작습니다."
          except Exception as error:
              reason = f"S3를 확인하지 못했습니다: {error}"

          boto3.client("sns").publish(
              TopicArn=os.environ["TOPIC_ARN"],
              Subject="[catteam] DB backup failed",
              Message=f"{today} DB 백업 확인 실패\n{reason}",
          )
    PY
  }
}

resource "aws_lambda_function" "backup_check" {
  function_name    = "catteam-backup-check"
  role             = aws_iam_role.backup_check.arn
  runtime          = "python3.13"
  handler          = "index.handler"
  timeout          = 30
  filename         = data.archive_file.backup_check.output_path
  source_code_hash = data.archive_file.backup_check.output_base64sha256

  environment {
    variables = {
      BUCKET    = aws_s3_bucket.backup.bucket
      TOPIC_ARN = aws_sns_topic.backup_alert.arn
    }
  }
}

# 4. Scheduler: 매일 05:00에 Lambda 깨우기
resource "aws_iam_role" "backup_check_scheduler" {
  name = "catteam-backup-check-scheduler-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "scheduler.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "backup_check_scheduler" {
  name = "invoke-backup-check"
  role = aws_iam_role.backup_check_scheduler.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.backup_check.arn
    }]
  })
}

resource "aws_scheduler_schedule" "backup_check" {
  name                         = "catteam-backup-check"
  schedule_expression          = "cron(0 5 * * ? *)"
  schedule_expression_timezone = "Asia/Seoul"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.backup_check.arn
    role_arn = aws_iam_role.backup_check_scheduler.arn
  }
}
