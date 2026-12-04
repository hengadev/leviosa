# ─────────────────────────────────────────────────────────────────────────────
# leviosa.care: the Leviosa rental website's demo (a separate repository,
# ../leviosa.care), served from this server on three hosts, one per
# interface: projet (public website), pro-projet (practitioner portal) and
# admin-projet (administration).
#
# It is a guest here today and is meant to own this server once Livio moves
# elsewhere: its own stack (/opt/leviosa-care) with its own Postgres
# container, its own buckets and IAM user. It shares only Caddy with Livio,
# and nothing of Livio's can reach its database.
#
#   media bucket    public-read objects (photos shown on the website); the
#                   app builds URLs as https://<bucket>.s3.<region>.amazonaws.com
#   private bucket  practitioners' supporting documents and invoices; no
#                   anonymous access, the app hands out presigned URLs
# Both take presigned PUTs from the browser, from the administration and the
# portal only (the public website uploads nothing), hence their CORS origins.
#
# The IAM key and bucket names are written into the Infisical project
# "Leviosa.care Project" (staging, folder /s3), which the Agent renders into the app's env
# file. Terraform's Infisical identity needs write access to that project.
#
# Recovery (the Ansible care role runs the jobs; ../leviosa.care's
# deploy/README.md has the procedures):
#   - both buckets are versioned: a deleted or replaced file stays
#     recoverable for var.media_noncurrent_version_days;
#   - the backups bucket receives the daily database dump and the weekly
#     Infisical snapshot, both age-encrypted, written by an IAM user that can
#     never delete (a leaked key or a compromised server cannot erase them);
#     its key goes to "Leviosa.care Project"/staging/backup.
# ─────────────────────────────────────────────────────────────────────────────

locals {
  care_upload_origins = ["https://admin-projet.${var.domain_name}", "https://pro-projet.${var.domain_name}"]

  care_buckets = {
    media   = "${var.bucket_prefix}-site-staging-media"
    private = "${var.bucket_prefix}-site-staging-private"
  }
  care_backup_bucket_name = "${var.bucket_prefix}-site-staging-backups"

  # "Leviosa.care Project"/staging/s3: the variable names the app reads (.env.example).
  # Listed statically: for_each cannot take keys of a map holding a secret.
  infisical_care_s3_names = toset([
    "S3_REGION", "S3_BUCKET", "S3_PRIVATE_BUCKET", "S3_ACCESS_KEY_ID", "S3_SECRET_ACCESS_KEY", "MEDIA_PUBLIC_BASE_URL",
  ])
  infisical_care_s3_values = {
    S3_REGION             = var.aws_region
    S3_BUCKET             = aws_s3_bucket.care["media"].bucket
    S3_PRIVATE_BUCKET     = aws_s3_bucket.care["private"].bucket
    S3_ACCESS_KEY_ID      = aws_iam_access_key.care.id
    S3_SECRET_ACCESS_KEY  = aws_iam_access_key.care.secret
    MEDIA_PUBLIC_BASE_URL = "https://${aws_s3_bucket.care["media"].bucket}.s3.${var.aws_region}.amazonaws.com"
  }
}

variable "care_infisical_project_id" {
  description = "ID of the Infisical project \"Leviosa.care Project\", where Terraform writes staging /s3"
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.care_infisical_project_id))
    error_message = "care_infisical_project_id must be the UUID of the Infisical project \"Leviosa.care Project\"; set it in terraform.tfvars."
  }
}

resource "aws_s3_bucket" "care" {
  for_each = local.care_buckets
  bucket   = each.value

  tags = {
    Name        = "leviosa.care ${each.key} - staging"
    Environment = "staging"
    App         = "leviosa.care"
  }
}

resource "aws_s3_bucket_versioning" "care" {
  for_each = local.care_buckets
  bucket   = aws_s3_bucket.care[each.key].id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "care" {
  for_each = local.care_buckets
  bucket   = aws_s3_bucket.care[each.key].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# The private bucket blocks everything public; the media bucket allows only
# the bucket policy below (no ACLs: ownership stays BucketOwnerEnforced).
resource "aws_s3_bucket_public_access_block" "care" {
  for_each = local.care_buckets
  bucket   = aws_s3_bucket.care[each.key].id

  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = each.key == "private"
  restrict_public_buckets = each.key == "private"
}

resource "aws_s3_bucket_policy" "care_media_public_read" {
  bucket = aws_s3_bucket.care["media"].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PublicReadObjects"
      Effect    = "Allow"
      Principal = "*"
      Action    = ["s3:GetObject"]
      Resource  = ["${aws_s3_bucket.care["media"].arn}/*"]
    }]
  })

  # S3 refuses a public policy while the block is still on.
  depends_on = [aws_s3_bucket_public_access_block.care]
}

resource "aws_s3_bucket_cors_configuration" "care" {
  for_each = local.care_buckets
  bucket   = aws_s3_bucket.care[each.key].id

  cors_rule {
    allowed_methods = ["PUT", "GET", "HEAD"]
    allowed_origins = local.care_upload_origins
    allowed_headers = ["*"]
    expose_headers  = ["ETag"]
    max_age_seconds = 3600
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "care" {
  for_each = local.care_buckets
  bucket   = aws_s3_bucket.care[each.key].id

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  rule {
    id     = "expire-noncurrent-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = var.media_noncurrent_version_days
    }
  }

  # Lifecycle rules apply to versions, so versioning must be on first.
  depends_on = [aws_s3_bucket_versioning.care]
}

resource "aws_iam_user" "care" {
  name = "${var.project_name}-care-staging-app"
  tags = {
    Environment = "staging"
    App         = "leviosa.care"
  }
}

resource "aws_iam_user_policy" "care" {
  name = "${var.project_name}-care-staging-buckets"
  user = aws_iam_user.care.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListOwnBuckets"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [for b in aws_s3_bucket.care : b.arn]
      },
      {
        Sid      = "ReadWriteOwnObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = [for b in aws_s3_bucket.care : "${b.arn}/*"]
      },
    ]
  })
}

# Rotate with: ./tf.sh apply -replace=aws_iam_access_key.care
resource "aws_iam_access_key" "care" {
  user = aws_iam_user.care.name
}

resource "infisical_secret" "care_s3" {
  for_each = local.infisical_care_s3_names

  workspace_id = var.care_infisical_project_id
  env_slug     = "staging"
  folder_path  = "/s3"
  name         = each.key
  value        = local.infisical_care_s3_values[each.key]
}

# ─────────────────────────────────────────────────────────────────────────────
# Backups: the bucket and its writer (roles/care: leviosa-care-backup daily,
# leviosa-care-snapshot weekly). Same shape as Livio's (backups.tf).
# ─────────────────────────────────────────────────────────────────────────────

resource "aws_s3_bucket" "care_backups" {
  bucket = local.care_backup_bucket_name

  tags = {
    Name        = "leviosa.care backups - staging"
    Environment = "staging"
    App         = "leviosa.care"
  }
}

resource "aws_s3_bucket_versioning" "care_backups" {
  bucket = aws_s3_bucket.care_backups.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "care_backups" {
  bucket = aws_s3_bucket.care_backups.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "care_backups" {
  bucket = aws_s3_bucket.care_backups.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "care_backups" {
  bucket = aws_s3_bucket.care_backups.id

  rule {
    id     = "expire-backups"
    status = "Enabled"

    filter {}

    expiration {
      days = var.backup_retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = var.backup_noncurrent_version_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  depends_on = [aws_s3_bucket_versioning.care_backups]
}

resource "aws_iam_user" "care_backup" {
  name = "${var.project_name}-care-staging-backup"
  tags = {
    Environment = "staging"
    App         = "leviosa.care"
  }
}

# List, read and write; never delete, never touch the bucket's configuration.
resource "aws_iam_user_policy" "care_backup" {
  name = "${var.project_name}-care-staging-backup-write-no-delete"
  user = aws_iam_user.care_backup.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListBackupBucket"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [aws_s3_bucket.care_backups.arn]
      },
      {
        Sid      = "ReadWriteBackupObjects"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:AbortMultipartUpload"]
        Resource = ["${aws_s3_bucket.care_backups.arn}/*"]
      },
    ]
  })
}

# Rotate with: ./tf.sh apply -replace=aws_iam_access_key.care_backup
resource "aws_iam_access_key" "care_backup" {
  user = aws_iam_user.care_backup.name
}

# "Leviosa.care Project"/staging/backup: what backup.env (the Agent's
# `backup` template, env `care`) gives the jobs. The folder must exist.
locals {
  infisical_care_backup_names = toset([
    "BACKUP_AWS_ACCESS_KEY_ID", "BACKUP_AWS_SECRET_ACCESS_KEY", "BACKUP_S3_BUCKET", "BACKUP_AWS_REGION",
  ])
  infisical_care_backup_values = {
    BACKUP_AWS_ACCESS_KEY_ID     = aws_iam_access_key.care_backup.id
    BACKUP_AWS_SECRET_ACCESS_KEY = aws_iam_access_key.care_backup.secret
    BACKUP_S3_BUCKET             = aws_s3_bucket.care_backups.bucket
    BACKUP_AWS_REGION            = var.aws_region
  }
}

resource "infisical_secret" "care_backup" {
  for_each = local.infisical_care_backup_names

  workspace_id = var.care_infisical_project_id
  env_slug     = "staging"
  folder_path  = "/backup"
  name         = each.key
  value        = local.infisical_care_backup_values[each.key]
}
