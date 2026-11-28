#!/usr/bin/env bash
#
# scripts/seed-aws-secrets.sh
#
# Creates or updates the three AWS Secrets Manager secrets consumed by the
# ExternalSecrets (chatapp/backend, chatapp/mongodb, chatapp/grafana) as JSON
# documents. NEVER prints secret values - only names and ARNs.
#
# Usage:
#   AWS_REGION=ap-south-1 ./scripts/seed-aws-secrets.sh [--dry-run]
#
# Requires: aws CLI (v2), openssl. Run from anywhere.
#
set -euo pipefail

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
fi

AWS_REGION="${AWS_REGION:-ap-south-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"

# --- helpers -----------------------------------------------------------------
say()  { printf '%s\n' "$*"; }
note() { printf '[seed] %s\n' "$*"; }
die()  { printf '[seed] ERROR: %s\n' "$*" >&2; exit 1; }

# Print an ARN or the literal "<unset>" placeholder - never a value.
arn_of() { printf 'arn:aws:secretsmanager:%s:%s:secret:%s-??????' "$AWS_REGION" "$2" "$1"; }

# Generate random values with openssl. Values are captured into variables and
# never echoed.
gen_hex()  { openssl rand -hex "$1"; }
# `cut` reads the full stream, so no SIGPIPE from tr (unlike head -c).
gen_alnum() {
  local len="$1"
  openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-"$len"
}

# create-or-update <secret-name> <json-string>
upsert_secret() {
  local name="$1" json="$2" arn
  if $DRY_RUN; then
    note "[dry-run] would upsert secret '$name'"
    return
  fi
  if aws secretsmanager describe-secret --secret-id "$name" >/dev/null 2>&1; then
    arn=$(aws secretsmanager put-secret-value --secret-id "$name" --secret-string "$json" --query 'ARN' --output text)
    note "updated  $name"
  else
    arn=$(aws secretsmanager create-secret --name "$name" --secret-string "$json" --query 'ARN' --output text)
    note "created  $name"
  fi
  note "         $(printf 'arn: %s' "$arn" | sed 's/-??????.*//')…"
}

# --- preflight ---------------------------------------------------------------
# jq and openssl build the payloads even in dry-run; aws is only needed for
# the real run.
command -v jq >/dev/null 2>&1 || die "jq not found"
command -v openssl >/dev/null 2>&1 || die "openssl not found"
if $DRY_RUN; then
  note "dry-run: no AWS calls will be made"
else
  command -v aws >/dev/null 2>&1 || die "aws CLI not found"
  aws sts get-caller-identity >/dev/null 2>&1 || die "AWS credentials not usable (aws sts get-caller-identity failed)"
fi

# --- generate values (never printed) -----------------------------------------
JWT_SECRET="$(gen_hex 48)"
MONGO_PASSWORD="$(gen_alnum 32)"
GRAFANA_PASSWORD="$(gen_alnum 24)"

MONGO_USERNAME="${MONGO_USERNAME:-chatapp-admin}"

# Cloudinary values come from the environment when provided; otherwise the
# literal "unset" placeholder is stored and a note is printed: image upload
# stays disabled until real values are set.
CLOUDINARY_CLOUD_NAME="${CLOUDINARY_CLOUD_NAME:-unset}"
CLOUDINARY_API_KEY="${CLOUDINARY_API_KEY:-unset}"
CLOUDINARY_API_SECRET="${CLOUDINARY_API_SECRET:-unset}"
if [[ "$CLOUDINARY_API_SECRET" == "unset" ]]; then
  note "CLOUDINARY_* not set - storing 'unset' placeholders (image upload stays disabled)"
fi

# --- build JSON payloads (values stay in shell variables only) ---------------
BACKEND_JSON=$(jq -n \
  --arg jwt "$JWT_SECRET" \
  --arg ccn "$CLOUDINARY_CLOUD_NAME" \
  --arg cak "$CLOUDINARY_API_KEY" \
  --arg cas "$CLOUDINARY_API_SECRET" \
  '{ "jwt-secret": $jwt, "cloudinary-cloud-name":$ccn, "cloudinary-api-key":$cak, "cloudinary-api-secret":$cas}')
MONGO_JSON=$(jq -n \
  --arg u "$MONGO_USERNAME" \
  --arg p "$MONGO_PASSWORD" \
  '{username:$u, password:$p}')
GRAFANA_JSON=$(jq -n \
  --arg u "${GRAFANA_ADMIN_USER:-admin}" \
  --arg p "$GRAFANA_PASSWORD" \
  '{ "admin-user": $u, "admin-password": $p }')

command -v jq >/dev/null 2>&1 || die "jq not found"

# --- create or update --------------------------------------------------------
ACCOUNT_ID="unknown"
if ! $DRY_RUN; then
  ACCOUNT_ID=$(aws sts get-caller-identity --query 'Account' --output text)
fi

upsert_secret "chatapp/backend"  "$BACKEND_JSON"
upsert_secret "chatapp/mongodb"  "$MONGO_JSON"
upsert_secret "chatapp/grafana"  "$GRAFANA_JSON"

# --- summary (names/ARNs only) ------------------------------------------------
echo
note "done. Secrets (values never printed):"
note "  chatapp/backend  arn: $(arn_of chatapp/backend "$ACCOUNT_ID")"
note "  chatapp/mongodb  arn: $(arn_of chatapp/mongodb "$ACCOUNT_ID")"
note "  chatapp/grafana  arn: $(arn_of chatapp/grafana "$ACCOUNT_ID")"
note "ExternalSecrets will reconcile these within ~1h (or immediately on first create)."
