variable "aws_region" { type = string }
variable "instance_type" { type = string }
variable "tailscale_auth_key" {
    type      = string
    sensitive = true
}
variable "db_password" {
    type      = string
    sensitive = true
}
variable "app_ami_id" {
    type        = string
    description = "앱을 설치해서 구운 AMI의 ID"
}
variable "app_db_password" {
    type        = string
    sensitive   = true
    description = "앱 전용 DB 계정(appuser)의 비밀번호"
}

variable "backup_source" {
  type        = string
  default     = "onprem" # 이관이 끝나면 "rds"로 바꾸고 apply
  description = "무엇을 백업할지: onprem 또는 rds"

  validation {
    condition     = contains(["onprem", "rds"], var.backup_source)
    error_message = "backup_source는 onprem 또는 rds만 가능합니다."
  }
}

variable "onprem_db" {
  type = object({
    host = string # 사내 DB의 IP
    name = string # DB 이름
    user = string # 백업용 읽기 계정
  })
}

variable "onprem_db_password" {
  type      = string
  sensitive = true
}

variable "alert_email" {
  type        = string
}
