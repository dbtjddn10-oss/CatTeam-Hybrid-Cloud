# 주문 접수 대기열: 요청이 몰리거나 DB가 멈춰도 접수한 주문을 잃지 않는다
#
# 순서: 사용자 → ALB(/order) → 접수 Lambda → SQS → 처리 Lambda → RDS(orders 테이블)
#       5번 실패한 주문 → DLQ → CloudWatch 경보 → 메일
#
# apply 전에 할 일
# 1. 같은 폴더에 pg8000-layer.zip을 넣는다 (Lambda가 PostgreSQL에 접속할 때 쓰는 프로그램)
# 2. RDS의 appdb에 dbadmin으로 접속해 테이블을 만든다
#      CREATE TABLE public.orders (
#        order_id   uuid PRIMARY KEY,
#        customer   varchar(30) NOT NULL,
#        item       varchar(30) NOT NULL,
#        quantity   integer NOT NULL CHECK (quantity BETWEEN 1 AND 99),
#        ordered_at timestamptz NOT NULL,
#        saved_at   timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP
#      );
#      GRANT SELECT, INSERT ON public.orders TO appuser;

# 1. SQS: 주문을 보관하는 대기열과, 계속 실패한 주문을 따로 두는 DLQ
resource "aws_sqs_queue" "order_dlq" {
  name                      = "catteam-order-dlq.fifo"
  fifo_queue                = true
  message_retention_seconds = 1209600 # 14일
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "order" {
  name                       = "catteam-order.fifo"
  fifo_queue                 = true # 같은 고객의 주문은 순서대로
  message_retention_seconds  = 1209600
  visibility_timeout_seconds = 90 # 저장에 실패하면 이 시간 뒤에 다시 시도 (처리 Lambda 제한 시간의 6배)
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.order_dlq.arn
    maxReceiveCount     = 5 # 5번 실패하면 DLQ로
  })
}

# 2. 접수 Lambda: 주문을 받아 SQS에 넣기만 한다 (VPC 밖, DB 권한 없음)
resource "aws_iam_role" "order_receiver" {
  name = "catteam-order-receiver-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "order_receiver_logs" {
  role       = aws_iam_role.order_receiver.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "order_receiver" {
  name = "send-order"
  role = aws_iam_role.order_receiver.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "sqs:SendMessage"
      Resource = aws_sqs_queue.order.arn
    }]
  })
}

data "archive_file" "order_receiver" {
  type        = "zip"
  output_path = "${path.module}/order_receiver.zip"

  source {
    filename = "index.py"
    content  = <<-PY
      import base64
      import hashlib
      import html
      import json
      import os
      import uuid
      from datetime import datetime, timezone
      from urllib.parse import parse_qs

      import boto3

      sqs = boto3.client("sqs")
      ITEMS = ["사료", "간식", "장난감"]


      def page(status, body):
          return {
              "statusCode": status,
              "isBase64Encoded": False,
              "headers": {"Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store"},
              "body": f"<!doctype html><html lang='ko'><meta charset='utf-8'><title>주문</title>{body}</html>",
          }


      def show_form():
          # 주문 번호를 화면을 열 때 만든다. 버튼을 두 번 눌러도 번호가 같아서 한 번만 저장된다
          options = "".join(f"<option>{item}</option>" for item in ITEMS)
          return page(200, f"""
              <h1>주문하기</h1>
              <form method="post" action="/order">
                <input type="hidden" name="order_id" value="{uuid.uuid4()}">
                <p>이름 <input name="customer" maxlength="30" required></p>
                <p>상품 <select name="item">{options}</select></p>
                <p>수량 <input name="quantity" type="number" min="1" max="99" value="1" required></p>
                <button>주문</button>
              </form>""")


      def read_order(event):
          body = event.get("body") or ""
          if event.get("isBase64Encoded"):
              body = base64.b64decode(body).decode("utf-8")
          form = {key: values[0].strip() for key, values in parse_qs(body).items()}

          order = {
              "order_id": str(uuid.UUID(form["order_id"])),
              "customer": form["customer"],
              "item": form["item"],
              "quantity": int(form["quantity"]),
              "ordered_at": datetime.now(timezone.utc).isoformat(),
          }
          if not 1 <= len(order["customer"]) <= 30 or not order["customer"].isprintable():
              raise ValueError("customer")
          if order["item"] not in ITEMS or not 1 <= order["quantity"] <= 99:
              raise ValueError("item or quantity")
          return order


      def handler(event, context):
          if event["httpMethod"] == "GET":
              return show_form()
          if event["httpMethod"] != "POST":
              return page(405, "<h1>지원하지 않는 요청입니다</h1>")

          try:
              order = read_order(event)
          except (KeyError, ValueError):
              return page(400, "<h1>주문 내용을 확인해 주세요</h1><a href='/order'>다시 주문하기</a>")

          try:
              sqs.send_message(
                  QueueUrl=os.environ["QUEUE_URL"],
                  MessageBody=json.dumps(order, ensure_ascii=False),
                  # 고객별로 묶어 순서를 지킨다. 한글은 쓸 수 없어 해시로 바꾼다
                  MessageGroupId=hashlib.sha256(order["customer"].encode()).hexdigest(),
                  MessageDeduplicationId=order["order_id"],
              )
          except Exception as error:
              print("SQS 넣기 실패", order["order_id"], error)
              return page(503, "<h1>접수하지 못했습니다. 잠시 뒤 다시 주문해 주세요</h1>")

          print("접수", order["order_id"])
          return page(202, f"""
              <h1>주문이 접수되었습니다</h1>
              <p>{html.escape(order["customer"])}님, {order["item"]} {order["quantity"]}개</p>
              <p>주문 번호: {order["order_id"]}</p>
              <a href="/order">또 주문하기</a>""")
    PY
  }
}

resource "aws_lambda_function" "order_receiver" {
  function_name    = "catteam-order-receiver"
  role             = aws_iam_role.order_receiver.arn
  runtime          = "python3.13"
  handler          = "index.handler"
  timeout          = 10
  filename         = data.archive_file.order_receiver.output_path
  source_code_hash = data.archive_file.order_receiver.output_base64sha256

  environment {
    variables = { QUEUE_URL = aws_sqs_queue.order.url }
  }
}

# 3. ALB: /order만 접수 Lambda로, 나머지는 지금처럼 앱 서버로
resource "aws_lb_target_group" "order" {
  name        = "catteam-order-tg"
  target_type = "lambda"
}

resource "aws_lambda_permission" "order_alb" {
  statement_id  = "AllowAlb"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.order_receiver.function_name
  principal     = "elasticloadbalancing.amazonaws.com"
  source_arn    = aws_lb_target_group.order.arn
}

resource "aws_lb_target_group_attachment" "order" {
  target_group_arn = aws_lb_target_group.order.arn
  target_id        = aws_lambda_function.order_receiver.arn
  depends_on       = [aws_lambda_permission.order_alb]
}

resource "aws_lb_listener_rule" "order" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  condition {
    path_pattern { values = ["/order"] }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.order.arn
  }
}

# 4. 처리 Lambda의 보안 그룹: RDS 5432로만 나간다
resource "aws_security_group" "order_worker" {
  name   = "catteam-order-worker-sg"
  vpc_id = aws_vpc.main.id
}

resource "aws_vpc_security_group_egress_rule" "order_worker_to_db" {
  security_group_id            = aws_security_group.order_worker.id
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = aws_security_group.db.id
}

resource "aws_vpc_security_group_ingress_rule" "db_from_order_worker" {
  security_group_id            = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = aws_security_group.order_worker.id
}

# 5. 처리 Lambda: SQS에서 꺼낸 주문을 RDS에 저장한다 (VPC 안)
resource "aws_iam_role" "order_worker" {
  name = "catteam-order-worker-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

# VPC 안에 랜카드(ENI)를 만들고 실행 기록을 남기는 권한
resource "aws_iam_role_policy_attachment" "order_worker_vpc" {
  role       = aws_iam_role.order_worker.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

resource "aws_iam_role_policy" "order_worker" {
  name = "receive-order"
  role = aws_iam_role.order_worker.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
      Resource = aws_sqs_queue.order.arn
    }]
  })
}

data "archive_file" "order_worker" {
  type        = "zip"
  output_path = "${path.module}/order_worker.zip"

  source {
    filename = "index.py"
    content  = <<-PY
      import json
      import os
      import ssl

      import pg8000.dbapi


      def connect():
          # 통신을 암호화한다. 앱의 sslmode=require처럼 인증서가 진짜인지까지는 확인하지 않는다
          tls = ssl.create_default_context()
          tls.check_hostname = False
          tls.verify_mode = ssl.CERT_NONE
          return pg8000.dbapi.connect(
              host=os.environ["DB_HOST"],
              port=int(os.environ["DB_PORT"]),
              database=os.environ["DB_NAME"],
              user=os.environ["DB_USER"],
              password=os.environ["DB_PASSWORD"],
              ssl_context=tls,
              timeout=5,
          )


      def handler(event, context):
          # batch_size가 1이라 주문은 한 건씩 온다
          # 여기서 오류가 나면 SQS가 주문을 지우지 않고 90초 뒤에 다시 준다
          order = json.loads(event["Records"][0]["body"])
          connection = connect()
          try:
              cursor = connection.cursor()
              cursor.execute(
                  "INSERT INTO public.orders (order_id, customer, item, quantity, ordered_at)"
                  " VALUES (%s, %s, %s, %s, %s)"
                  " ON CONFLICT (order_id) DO NOTHING",  # 같은 주문이 또 와도 한 번만 저장
                  (order["order_id"], order["customer"], order["item"], order["quantity"], order["ordered_at"]),
              )
              saved = cursor.rowcount
              connection.commit()
          finally:
              connection.close()
          print("저장" if saved else "이미 저장된 주문", order["order_id"])
    PY
  }
}

resource "aws_lambda_layer_version" "pg8000" {
  layer_name          = "catteam-pg8000"
  filename            = "${path.module}/pg8000-layer.zip"
  source_code_hash    = filebase64sha256("${path.module}/pg8000-layer.zip")
  compatible_runtimes = ["python3.13"]
}

resource "aws_lambda_function" "order_worker" {
  function_name    = "catteam-order-worker"
  role             = aws_iam_role.order_worker.arn
  runtime          = "python3.13"
  handler          = "index.handler"
  timeout          = 15
  filename         = data.archive_file.order_worker.output_path
  source_code_hash = data.archive_file.order_worker.output_base64sha256
  layers           = [aws_lambda_layer_version.pg8000.arn]

  vpc_config {
    subnet_ids         = [aws_subnet.private[0].id, aws_subnet.private[1].id]
    security_group_ids = [aws_security_group.order_worker.id]
  }

  environment {
    variables = {
      DB_HOST     = aws_db_instance.main.address
      DB_PORT     = local.db_port
      DB_NAME     = "appdb"
      DB_USER     = "appuser"
      DB_PASSWORD = var.app_db_password
    }
  }

  depends_on = [aws_iam_role_policy_attachment.order_worker_vpc]
}

# SQS에 주문이 들어오면 처리 Lambda를 부른다
resource "aws_lambda_event_source_mapping" "order" {
  event_source_arn = aws_sqs_queue.order.arn
  function_name    = aws_lambda_function.order_worker.arn
  batch_size       = 1
  enabled          = true # DB 전환 때 false로 바꾸면 접수는 계속 받고 저장만 멈춘다

  scaling_config {
    maximum_concurrency = 2 # 동시에 2개까지만 실행해 DB 연결이 몰리지 않게
  }

  depends_on = [aws_iam_role_policy.order_worker]
}

# 6. DLQ에 주문이 하나라도 있으면 메일
resource "aws_cloudwatch_metric_alarm" "order_dlq" {
  alarm_name          = "catteam-order-dlq"
  alarm_description   = "저장에 5번 실패한 주문이 DLQ에 있습니다. 원인을 고친 뒤 SQS 콘솔에서 재전송(redrive)하세요."
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.order_dlq.name }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.backup_alert.arn]
}
