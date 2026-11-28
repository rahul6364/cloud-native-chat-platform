# STACK 1: bootstrap — local state, applied once, then never touched again.
# Creates the S3 bucket that holds the remote state for every other stack.
# State locking for the other stacks uses S3 native locking (use_lockfile),
# so no DynamoDB table is needed.

data "aws_caller_identity" "current" {}

locals {
  tfstate_bucket = "chatapp-tfstate-${data.aws_caller_identity.current.account_id}-ap-south-1"
}

resource "aws_s3_bucket" "tfstate" {
  bucket = local.tfstate_bucket

  # Deliberate accepted findings on this bucket:
  # - checkov:skip=CKV_AWS_18:no access logging; state writes are tiny and versioned, and a log bucket would itself need the same hardening
  # - checkov:skip=CKV_AWS_144:no cross-region replication; single-region state, protected by versioning + prevent_destroy
  # - checkov:skip=CKV_AWS_145:SSE-S3 (AES256) is the accepted level for terraform state files; no CMK key management burden
  # - checkov:skip=CKV2_AWS_62:no S3 event notifications; nothing consumes state object events

  # Bucket holds the only copy of the other stacks' state.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_policy" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  # Depends on the public access block so the policy attach does not race it.
  depends_on = [aws_s3_bucket_public_access_block.tfstate]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.tfstate.arn,
          "${aws_s3_bucket.tfstate.arn}/*",
        ]
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      },
    ]
  })
}

# Trim old object versions so the state history does not grow forever.
# Current versions are never expired.
resource "aws_s3_bucket_lifecycle_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  depends_on = [aws_s3_bucket_versioning.tfstate]

  rule {
    id     = "expire-noncurrent-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 90
    }

    # Abort multipart uploads that stall, so no orphaned parts linger in S3.
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}
