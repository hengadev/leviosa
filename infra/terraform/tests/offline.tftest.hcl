# Offline checks of what this configuration would create: `make test`
# (`terraform test`). Every provider is mocked, so nothing is contacted and no
# credential is needed. Values AWS would compute (ARNs, access keys) are
# pinned below so the assertions can tell staging's from production's.

mock_provider "aws" {
  override_during = plan
}

mock_provider "hcloud" {
  override_during = plan
}

mock_provider "cloudflare" {
  override_during = plan
}

mock_provider "infisical" {
  override_during = plan
}

# Mock providers cannot import: stand in for the state bucket (backend.tf).
override_resource {
  target          = aws_s3_bucket.terraform_state
  override_during = plan
  values          = { arn = "arn:aws:s3:::leviosa-terraform-state" }
}

override_resource {
  target          = aws_s3_bucket_versioning.terraform_state
  override_during = plan
}

override_resource {
  target          = aws_s3_bucket_server_side_encryption_configuration.terraform_state
  override_during = plan
}

override_resource {
  target          = aws_s3_bucket_public_access_block.terraform_state
  override_during = plan
}

# Documentation addresses (RFC 5737, RFC 3849) for the server's primary IPs,
# so the DNS assertions can compare the records' content.
override_resource {
  target          = hcloud_primary_ip.main["ipv4"]
  override_during = plan
  values          = { ip_address = "192.0.2.10" }
}

override_resource {
  target          = hcloud_primary_ip.main["ipv6"]
  override_during = plan
  values          = { ip_network = "2001:db8:10::/64" }
}

override_resource {
  target          = aws_s3_bucket.media["staging"]
  override_during = plan
  values          = { arn = "arn:aws:s3:::leviosa-care-staging-media" }
}

override_resource {
  target          = aws_s3_bucket.media["prod"]
  override_during = plan
  values          = { arn = "arn:aws:s3:::leviosa-care-prod-media" }
}

override_resource {
  target          = aws_s3_bucket.backups
  override_during = plan
  values          = { arn = "arn:aws:s3:::leviosa-care-prod-backups" }
}

override_resource {
  target          = aws_s3_bucket.care_backups
  override_during = plan
  values          = { arn = "arn:aws:s3:::leviosa-care-site-staging-backups" }
}

override_resource {
  target          = aws_kms_key.encx["staging"]
  override_during = plan
  values = {
    arn    = "arn:aws:kms:eu-central-1:111111111111:key/00000000-0000-0000-0000-00000000000a"
    key_id = "00000000-0000-0000-0000-00000000000a"
  }
}

override_resource {
  target          = aws_kms_key.encx["prod"]
  override_during = plan
  values = {
    arn    = "arn:aws:kms:eu-central-1:111111111111:key/00000000-0000-0000-0000-00000000000b"
    key_id = "00000000-0000-0000-0000-00000000000b"
  }
}

override_resource {
  target          = aws_iam_access_key.app["staging"]
  override_during = plan
  values          = { id = "AKIASTAGINGAPP", secret = "staging-app-secret" }
}

override_resource {
  target          = aws_iam_access_key.app["prod"]
  override_during = plan
  values          = { id = "AKIAPRODAPP", secret = "prod-app-secret" }
}

override_resource {
  target          = aws_iam_access_key.backup
  override_during = plan
  values          = { id = "AKIAPRODBACKUP", secret = "prod-backup-secret" }
}

variables {
  # What tf.sh provides from Infisical leviosa-infra.
  hcloud_token     = "test-hcloud-token"
  cloudflare_token = "test-cloudflare-token"
  # terraform.tfvars holds a placeholder until the operator fills it in.
  infisical_project_id      = "00000000-0000-0000-0000-000000000000"
  care_infisical_project_id = "00000000-0000-0000-0000-000000000000"
}

# ---------------------------------------------------------------------------
# IAM: each app user gets its own bucket and its own key, nothing else
# ---------------------------------------------------------------------------

run "app_policy_names_only_its_own_bucket_and_key" {
  command = plan

  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_user_policy.app["staging"].policy).Statement : s.Resource
      ])) == toset([
      "arn:aws:s3:::leviosa-care-staging-media",
      "arn:aws:s3:::leviosa-care-staging-media/*",
      "arn:aws:kms:eu-central-1:111111111111:key/00000000-0000-0000-0000-00000000000a",
    ])
    error_message = "The staging app policy must name only the staging media bucket and the staging KMS key."
  }

  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_user_policy.app["prod"].policy).Statement : s.Resource
      ])) == toset([
      "arn:aws:s3:::leviosa-care-prod-media",
      "arn:aws:s3:::leviosa-care-prod-media/*",
      "arn:aws:kms:eu-central-1:111111111111:key/00000000-0000-0000-0000-00000000000b",
    ])
    error_message = "The prod app policy must name only the prod media bucket and the prod KMS key."
  }

  assert {
    condition = alltrue([
      for env in ["staging", "prod"] : toset(flatten([
        for s in jsondecode(aws_iam_user_policy.app[env].policy).Statement : s.Action
        ])) == toset([
        "s3:ListBucket", "s3:GetObject", "s3:PutObject", "s3:DeleteObject",
        "kms:Encrypt", "kms:Decrypt", "kms:GenerateDataKey*", "kms:DescribeKey",
      ])
    ])
    error_message = "An app policy may allow only list/get/put/delete on its bucket and encrypt/decrypt/generate-data-key/describe on its key."
  }

  assert {
    condition = alltrue([
      for env in ["staging", "prod"] : alltrue([
        for s in jsondecode(aws_iam_user_policy.app[env].policy).Statement :
        s.Effect == "Allow" && toset(keys(s)) == toset(["Sid", "Effect", "Action", "Resource"])
      ])
    ])
    error_message = "App policy statements must be plain Allow statements (no NotAction/NotResource, no conditions to reason about)."
  }

  assert {
    condition     = aws_iam_user_policy.app["staging"].user == "leviosa-staging-app" && aws_iam_user_policy.app["prod"].user == "leviosa-prod-app"
    error_message = "Each app policy must be attached to its own environment's app user."
  }
}

run "no_app_or_backup_user_can_delete_or_disable_a_key" {
  command = plan

  assert {
    condition = alltrue([
      for policy in [
        aws_iam_user_policy.app["staging"].policy,
        aws_iam_user_policy.app["prod"].policy,
        aws_iam_user_policy.backup.policy,
        ] : alltrue([
          for action in flatten([for s in jsondecode(policy).Statement : s.Action]) :
          !contains(["*", "kms:*"], action) && !can(regex("^kms:(ScheduleKeyDeletion|DisableKey|Delete|CancelKeyDeletion|PutKeyPolicy|Create|Update|Enable|Disable|Revoke|Retire)", action))
      ])
    ])
    error_message = "No app or backup policy may grant kms:*, key deletion/disabling or any key administration."
  }
}

run "backup_user_can_write_and_read_but_not_delete" {
  command = plan

  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_user_policy.backup.policy).Statement : s.Action
    ])) == toset(["s3:ListBucket", "s3:GetObject", "s3:PutObject", "s3:AbortMultipartUpload"])
    error_message = "The backup policy may allow only list, get, put and abort-multipart-upload."
  }

  assert {
    condition = alltrue([
      for action in flatten([for s in jsondecode(aws_iam_user_policy.backup.policy).Statement : s.Action]) :
      !can(regex("^s3:(\\*|Delete|PutBucket|PutLifecycle)", action)) && !startswith(action, "kms:") && action != "*"
    ])
    error_message = "The backup user must not delete objects, change bucket settings or use KMS."
  }

  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_user_policy.backup.policy).Statement : s.Resource
    ])) == toset(["arn:aws:s3:::leviosa-care-prod-backups", "arn:aws:s3:::leviosa-care-prod-backups/*"])
    error_message = "The backup policy must name only the production backup bucket."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_user_policy.backup.policy).Statement :
      s.Effect == "Allow" && toset(keys(s)) == toset(["Sid", "Effect", "Action", "Resource"])
    ])
    error_message = "Backup policy statements must be plain Allow statements."
  }
}

run "care_backup_user_can_write_and_read_but_not_delete" {
  command = plan

  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_user_policy.care_backup.policy).Statement : s.Action
    ])) == toset(["s3:ListBucket", "s3:GetObject", "s3:PutObject", "s3:AbortMultipartUpload"])
    error_message = "leviosa.care's backup policy may allow only list, get, put and abort-multipart-upload."
  }

  assert {
    condition = toset(flatten([
      for s in jsondecode(aws_iam_user_policy.care_backup.policy).Statement : s.Resource
    ])) == toset(["arn:aws:s3:::leviosa-care-site-staging-backups", "arn:aws:s3:::leviosa-care-site-staging-backups/*"])
    error_message = "leviosa.care's backup policy must name only its own backup bucket."
  }

  assert {
    condition = alltrue([
      for b in ["media", "private"] : aws_s3_bucket_versioning.care[b].versioning_configuration[0].status == "Enabled"
    ]) && aws_s3_bucket_versioning.care_backups.versioning_configuration[0].status == "Enabled"
    error_message = "leviosa.care's buckets and its backup bucket must be versioned."
  }

  assert {
    condition = toset([for s in infisical_secret.care_backup : "${s.env_slug}${s.folder_path}/${s.name}"]) == toset([
      "staging/backup/BACKUP_AWS_ACCESS_KEY_ID", "staging/backup/BACKUP_AWS_SECRET_ACCESS_KEY",
      "staging/backup/BACKUP_S3_BUCKET", "staging/backup/BACKUP_AWS_REGION",
    ])
    error_message = "leviosa.care's backup key goes to staging /backup of its own project."
  }
}

# ---------------------------------------------------------------------------
# KMS and buckets
# ---------------------------------------------------------------------------

run "kms_key_per_environment" {
  command = plan

  assert {
    condition     = alltrue([for env in ["staging", "prod"] : aws_kms_key.encx[env].deletion_window_in_days == 30])
    error_message = "Each KMS key must have a 30-day deletion window."
  }

  assert {
    condition     = alltrue([for env in ["staging", "prod"] : aws_kms_key.encx[env].customer_master_key_spec == "SYMMETRIC_DEFAULT" && aws_kms_key.encx[env].key_usage == "ENCRYPT_DECRYPT"])
    error_message = "Each KMS key must be a symmetric encrypt/decrypt key."
  }

  assert {
    condition     = aws_kms_alias.encx["staging"].name == "alias/leviosa-staging" && aws_kms_alias.encx["prod"].name == "alias/leviosa-prod"
    error_message = "KMS aliases must be alias/leviosa-staging and alias/leviosa-prod."
  }

  assert {
    condition     = aws_kms_alias.encx["staging"].target_key_id == aws_kms_key.encx["staging"].key_id && aws_kms_alias.encx["prod"].target_key_id == aws_kms_key.encx["prod"].key_id
    error_message = "Each alias must point at its own environment's key."
  }
}

run "buckets_private_versioned_and_expiring" {
  command = plan

  assert {
    condition = alltrue([
      for b in concat([for env in ["staging", "prod"] : aws_s3_bucket_public_access_block.media[env]], [aws_s3_bucket_public_access_block.backups]) :
      b.block_public_acls && b.block_public_policy && b.ignore_public_acls && b.restrict_public_buckets
    ])
    error_message = "Media and backup buckets must block all public access."
  }

  assert {
    condition = alltrue([
      for v in concat([for env in ["staging", "prod"] : aws_s3_bucket_versioning.media[env]], [aws_s3_bucket_versioning.backups]) :
      v.versioning_configuration[0].status == "Enabled"
    ])
    error_message = "Media and backup buckets must be versioned."
  }

  assert {
    condition     = alltrue([for env in ["staging", "prod"] : aws_s3_bucket_lifecycle_configuration.media[env].rule[0].noncurrent_version_expiration[0].noncurrent_days == 30])
    error_message = "Non-current media versions must expire after 30 days."
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.backups.rule[0].expiration[0].days == var.backup_retention_days
    error_message = "Backups must expire through the lifecycle rule."
  }
}

# ---------------------------------------------------------------------------
# What Terraform writes into Infisical
# ---------------------------------------------------------------------------

run "infisical_aws_per_environment" {
  command = plan

  assert {
    condition = toset(keys(infisical_secret.aws)) == toset(flatten([
      for env in ["staging", "prod"] : [
        for name in ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_REGION", "S3_BUCKET_NAME", "ENCX_KMS_KEY_ARN", "ENCX_KMS_KEY_ALIAS"] :
        "${env}/${name}"
      ]
    ]))
    error_message = "Terraform must write exactly the six /aws keys into staging and prod."
  }

  assert {
    condition = alltrue([
      for k, s in infisical_secret.aws :
      s.folder_path == "/aws" && "${s.env_slug}/${s.name}" == k && s.workspace_id == "00000000-0000-0000-0000-000000000000"
    ])
    error_message = "Every /aws secret must go to its environment's /aws folder of the leviosa project."
  }

  assert {
    condition = (
      infisical_secret.aws["staging/AWS_ACCESS_KEY_ID"].value == "AKIASTAGINGAPP" &&
      infisical_secret.aws["staging/AWS_SECRET_ACCESS_KEY"].value == "staging-app-secret" &&
      infisical_secret.aws["prod/AWS_ACCESS_KEY_ID"].value == "AKIAPRODAPP" &&
      infisical_secret.aws["prod/AWS_SECRET_ACCESS_KEY"].value == "prod-app-secret"
    )
    error_message = "Each environment's /aws must hold its own app user's access key."
  }

  assert {
    condition = (
      infisical_secret.aws["staging/S3_BUCKET_NAME"].value == "leviosa-care-staging-media" &&
      infisical_secret.aws["prod/S3_BUCKET_NAME"].value == "leviosa-care-prod-media" &&
      infisical_secret.aws["staging/ENCX_KMS_KEY_ARN"].value == aws_kms_key.encx["staging"].arn &&
      infisical_secret.aws["prod/ENCX_KMS_KEY_ARN"].value == aws_kms_key.encx["prod"].arn &&
      infisical_secret.aws["staging/ENCX_KMS_KEY_ALIAS"].value == "alias/leviosa-staging" &&
      infisical_secret.aws["prod/ENCX_KMS_KEY_ALIAS"].value == "alias/leviosa-prod" &&
      infisical_secret.aws["staging/AWS_REGION"].value == "eu-central-1" &&
      infisical_secret.aws["prod/AWS_REGION"].value == "eu-central-1"
    )
    error_message = "Each environment's /aws must hold its own bucket, KMS key ARN and alias, and the region."
  }
}

run "infisical_backup_in_prod_only" {
  command = plan

  assert {
    condition     = toset(keys(infisical_secret.backup)) == toset(["BACKUP_AWS_ACCESS_KEY_ID", "BACKUP_AWS_SECRET_ACCESS_KEY", "BACKUP_S3_BUCKET", "BACKUP_AWS_REGION"])
    error_message = "Terraform must write exactly the four /backup keys."
  }

  assert {
    condition     = alltrue([for s in infisical_secret.backup : s.env_slug == "prod" && s.folder_path == "/backup"])
    error_message = "Backup credentials must go to prod /backup only."
  }

  assert {
    condition = (
      infisical_secret.backup["BACKUP_AWS_ACCESS_KEY_ID"].value == "AKIAPRODBACKUP" &&
      infisical_secret.backup["BACKUP_AWS_SECRET_ACCESS_KEY"].value == "prod-backup-secret" &&
      infisical_secret.backup["BACKUP_S3_BUCKET"].value == "leviosa-care-prod-backups" &&
      infisical_secret.backup["BACKUP_AWS_REGION"].value == "eu-central-1"
    )
    error_message = "prod /backup must hold the backup user's key, the backup bucket and the region."
  }
}

# ---------------------------------------------------------------------------
# Hetzner and Cloudflare
# ---------------------------------------------------------------------------

run "server_and_dns" {
  command = plan

  assert {
    condition     = hcloud_server.main.server_type == "cax11" && hcloud_server.main.location == "nbg1"
    error_message = "The server must be a cax11 in nbg1."
  }

  assert {
    condition     = alltrue([for ip in hcloud_primary_ip.main : !ip.auto_delete && ip.delete_protection])
    error_message = "Primary IPs must survive the server (no auto-delete, delete protection on)."
  }

  assert {
    condition = (
      toset([for r in cloudflare_dns_record.web : r.name]) == toset([for r in cloudflare_dns_record.web_aaaa : r.name]) &&
      toset([for r in cloudflare_dns_record.web : r.name]) == toset([
        "livio.leviosa.care", "admin.leviosa.care", "staff.leviosa.care",
        "staging.leviosa.care", "admin-staging.leviosa.care", "staff-staging.leviosa.care",
        "projet.leviosa.care", "pro-projet.leviosa.care", "admin-projet.leviosa.care",
        "alivia.leviosa.care", "app-alivia.leviosa.care", "console-alivia.leviosa.care",
      ])
    )
    error_message = "The server's hosts, each with an A and an AAAA record, must be exactly livio, admin, staff, staging, admin-staging, staff-staging, projet, pro-projet, admin-projet, alivia, app-alivia and console-alivia (no analytics)."
  }

  assert {
    condition = (
      aws_s3_bucket_public_access_block.care["private"].block_public_policy &&
      aws_s3_bucket_public_access_block.care["private"].restrict_public_buckets &&
      alltrue([for b in aws_s3_bucket_public_access_block.care : b.block_public_acls && b.ignore_public_acls])
    )
    error_message = "leviosa.care's private bucket must block all public access, and neither bucket may use ACLs."
  }

  assert {
    condition = (
      alltrue([for r in cloudflare_dns_record.web : r.type == "A" && r.content == hcloud_primary_ip.main["ipv4"].ip_address]) &&
      alltrue([for r in cloudflare_dns_record.web_aaaa : r.type == "AAAA" && r.content == cidrhost(hcloud_primary_ip.main["ipv6"].ip_network, 1)])
    )
    error_message = "Each server host must point straight at the server's IPs, not through the apex."
  }

  assert {
    condition = (
      cloudflare_dns_record.apex.name == "leviosa.care" && cloudflare_dns_record.apex.type == "CNAME" && cloudflare_dns_record.apex.content == "livio.leviosa.care" &&
      cloudflare_dns_record.www.name == "www.leviosa.care" && cloudflare_dns_record.www.type == "CNAME" && cloudflare_dns_record.www.content == "leviosa.care"
    )
    error_message = "The apex must be a CNAME to livio.leviosa.care, and www a CNAME to the apex."
  }

  assert {
    condition     = cloudflare_dns_record.apex.proxied && cloudflare_dns_record.www.proxied && alltrue([for r in concat(values(cloudflare_dns_record.web), values(cloudflare_dns_record.web_aaaa)) : r.proxied])
    error_message = "Every web record must be proxied by Cloudflare."
  }

  # Mail records from the email_* inputs (Zoho receives, Brevo sends).
  assert {
    condition = (
      toset(keys(cloudflare_dns_record.mx)) == toset(keys(var.email_mx_records)) &&
      alltrue([for k, r in cloudflare_dns_record.mx : r.name == "leviosa.care" && r.type == "MX" && r.content == k && r.priority == var.email_mx_records[k]])
    )
    error_message = "One MX record on the apex per email_mx_records entry, with its priority."
  }

  assert {
    condition = (
      length(cloudflare_dns_record.spf) == 1 &&
      cloudflare_dns_record.spf[0].name == "leviosa.care" &&
      cloudflare_dns_record.spf[0].content == "\"v=spf1 ${join(" ", [for d in var.email_spf_includes : "include:${d}"])} ~all\""
    )
    error_message = "One SPF record on the apex including every email_spf_includes domain, soft-failing the rest."
  }

  assert {
    condition = (
      toset([for r in cloudflare_dns_record.dkim : r.name]) == toset([for k, _ in var.email_dkim_records : "${k}.leviosa.care"]) &&
      alltrue([for k, r in cloudflare_dns_record.dkim : r.type == var.email_dkim_records[k].type && r.content == (r.type == "TXT" ? "\"${var.email_dkim_records[k].content}\"" : var.email_dkim_records[k].content)])
    )
    error_message = "One DKIM record per email_dkim_records entry: TXT content quoted, CNAME content as given."
  }

  assert {
    condition = (
      toset([for r in cloudflare_dns_record.verification : r.content]) == toset([for v in var.email_verification_txt : "\"${v}\""]) &&
      length(cloudflare_dns_record.dmarc) == (var.email_dmarc != "" ? 1 : 0) &&
      alltrue([for r in cloudflare_dns_record.dmarc : r.name == "_dmarc.leviosa.care" && r.content == "\"${var.email_dmarc}\""])
    )
    error_message = "The verification TXT records and the DMARC record must match their inputs."
  }

  assert {
    condition = !anytrue([
      for r in concat(values(cloudflare_dns_record.mx), cloudflare_dns_record.spf, values(cloudflare_dns_record.dkim), values(cloudflare_dns_record.verification), cloudflare_dns_record.dmarc) : r.proxied
    ])
    error_message = "No mail record may be proxied by Cloudflare."
  }
}

# ---------------------------------------------------------------------------
# Without tf.sh there are no credentials, and plan stops
# ---------------------------------------------------------------------------

run "direct_terraform_without_tf_sh_fails" {
  command = plan

  # What a bare `terraform plan` sees: no TF_VAR_* from Infisical.
  variables {
    hcloud_token     = ""
    cloudflare_token = ""
  }

  expect_failures = [
    var.hcloud_token,
    var.cloudflare_token,
  ]
}
