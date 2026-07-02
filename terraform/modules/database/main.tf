locals {
  is_replica = var.replicate_source_db != null
}

resource "aws_db_instance" "this" {
  identifier     = "${var.name_prefix}-postgres"
  instance_class = var.instance_class

  # Engine, storage, and credentials are inherited from the source when this
  # is a cross-region replica, so they must stay unset in that case.
  engine            = local.is_replica ? null : "postgres"
  engine_version    = local.is_replica ? null : var.engine_version
  allocated_storage = local.is_replica ? null : 20
  storage_type      = local.is_replica ? null : "gp3"
  db_name           = local.is_replica ? null : var.db_name
  username          = local.is_replica ? null : var.username
  password          = local.is_replica ? null : var.password

  replicate_source_db = var.replicate_source_db

  # A cross-region replica of an encrypted source must name a key in its own
  # region. The AWS managed alias/aws/rds key avoids a 1 USD per month CMK.
  storage_encrypted = true
  kms_key_id        = local.is_replica ? var.kms_key_arn : null

  db_subnet_group_name   = var.db_subnet_group_name
  vpc_security_group_ids = [var.security_group_id]
  publicly_accessible    = false
  multi_az               = false

  # The source needs backups enabled for cross-region replication to work.
  backup_retention_period = local.is_replica ? 0 : 1

  # Destroy-safe on purpose: this stack exists to be torn down cleanly.
  skip_final_snapshot        = true
  deletion_protection        = false
  delete_automated_backups   = true
  apply_immediately          = true
  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true

  tags = {
    Name = "${var.name_prefix}-postgres"
  }
}
