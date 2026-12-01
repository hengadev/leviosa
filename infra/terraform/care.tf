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
# Only a demo for now: no versioning and no backups. Before it hosts real
# data, give it the same treatment as Livio's media (s3.tf) and backups.
# ─────────────────────────────────────────────────────────────────────────────

locals {
  care_upload_origins = ["https://admin-projet.${var.domain_name}", "https://pro-projet.${var.domain_name}"]

  care_buckets = {
    media   = "${var.bucket_prefix}-site-staging-media"
    private = "${var.bucket_prefix}-site-staging-private"
  }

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
