#!/usr/bin/env bash
# Creates or updates the whole environment.
#   ALERT_EMAIL=you@example.com ./scripts/deploy.sh
# Optional: HA=false (cheaper demo: one NAT Gateway, Single-AZ database)
#           DOMAIN_NAME=app.example.com HOSTED_ZONE_ID=Z123 (custom domain, end-to-end TLS)
set -euo pipefail
source "$(dirname "$0")/config.sh"

: "${ALERT_EMAIL:?Set ALERT_EMAIL to the address that should receive alarms}"
HA="${HA:-true}"
DOMAIN_NAME="${DOMAIN_NAME:-}"
HOSTED_ZONE_ID="${HOSTED_ZONE_ID:-}"
if [[ -n "$DOMAIN_NAME" && -z "$HOSTED_ZONE_ID" ]]; then
  echo "HOSTED_ZONE_ID is required with DOMAIN_NAME" >&2; exit 1
fi
ALB_PORT=80; [[ -n "$DOMAIN_NAME" ]] && ALB_PORT=443

deploy() { # deploy <file> <layer> [Key=Value ...]
  local stack="$PROJECT-$2" status
  echo; echo "== $stack"
  # A stack whose first creation failed cannot be updated, only deleted.
  status="$(aws cloudformation describe-stacks --stack-name "$stack" \
    --query 'Stacks[0].StackStatus' --output text 2>/dev/null || true)"
  if [[ "$status" == ROLLBACK_COMPLETE ]]; then
    aws cloudformation delete-stack --stack-name "$stack"
    aws cloudformation wait stack-delete-complete --stack-name "$stack"
  fi
  aws cloudformation deploy --stack-name "$stack" \
    --template-file "$ROOT/infrastructure/$1" \
    --capabilities CAPABILITY_IAM --no-fail-on-empty-changeset \
    --tags "Project=$PROJECT" \
    --parameter-overrides "ProjectName=$PROJECT" "${@:3}"
}

PREFIX_LIST="$(aws ec2 describe-managed-prefix-lists \
  --filters Name=prefix-list-name,Values=com.amazonaws.global.cloudfront.origin-facing \
  --query 'PrefixLists[0].PrefixListId' --output text)"

deploy 01-network.yaml network "HighlyAvailableNat=$HA"
deploy 02-security.yaml security "CloudFrontPrefixListId=$PREFIX_LIST" "AlbPort=$ALB_PORT"
deploy 03-data.yaml data "MultiAz=$HA" "BackupRetentionDays=${BACKUP_DAYS:-7}"

# The package name contains a hash of the code: changed code = new launch template
# version = rolling update of the instances.
VERSION="$(cd "$ROOT/app" && cat app.py requirements.txt templates/*.html | sha256sum | cut -c1-12)"
PACKAGE="$(mktemp)"; trap 'rm -f "$PACKAGE"' EXIT
tar -czf "$PACKAGE" -C "$ROOT/app" app.py requirements.txt templates
aws s3 cp "$PACKAGE" "s3://$(output data ArtifactBucketName)/app/$VERSION.tar.gz"
aws s3 sync "$ROOT/app/static" "s3://$(output data StaticBucketName)/static" \
  --delete --cache-control "public,max-age=3600"

deploy 04-app.yaml app "AppPackageKey=app/$VERSION.tar.gz" \
  "DomainName=$DOMAIN_NAME" "HostedZoneId=$HOSTED_ZONE_ID"
deploy 05-edge.yaml edge "DomainName=$DOMAIN_NAME" "HostedZoneId=$HOSTED_ZONE_ID"
aws cloudfront create-invalidation --distribution-id "$(output edge DistributionId)" \
  --paths "/static/*" >/dev/null
deploy 06-monitoring.yaml monitoring "AlertEmail=$ALERT_EMAIL"

echo; echo "Ready: $(output edge Url)"
echo "Confirm the SNS subscription email, and run ./scripts/destroy.sh when you are done."
