resource "aws_db_subnet_group" "main" {
    name = "catteam-db-subnet-group"
    subnet_ids = [aws_subnet.private[2].id, aws_subnet.private[3].id]
}

resource "aws_db_parameter_group" "main" {
    name        = "catteam-postgres16"
    family      = "postgres16"

    parameter {
        name = "rds.logical_replication"
        value = "1"
        apply_method = "pending-reboot"
    }
}

resource "aws_db_instance" "main" {
    identifier = "catteam-db"
    engine = "postgres"
    engine_version = "16"
    instance_class = "db.t4g.micro"
    allocated_storage = 20
    storage_type = "gp3"
    storage_encrypted = true

    db_name = "appdb"
    username = "dbadmin"
    # manage_master_user_password = true
    password = var.db_password

    db_subnet_group_name = aws_db_subnet_group.main.name
    vpc_security_group_ids = [aws_security_group.db.id]
    parameter_group_name = aws_db_parameter_group.main.name
    publicly_accessible = false
    multi_az = true
    
    backup_retention_period = 1 # 무료 플랜 한도 때문에 1일
    skip_final_snapshot = true
}