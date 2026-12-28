terraform {
    required_version = "~>1.17.0"
    required_providers {
        aws = {
            source  = "hashicorp/aws"
            version = "~> 6.0"
        }
    }

    backend "s3" {
    bucket       = "CHANGE-ME-tfstate-bucket" # 각자 만든 S3 버킷 이름으로 바꾸기
    key          = "catteam/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
    region = var.aws_region
}