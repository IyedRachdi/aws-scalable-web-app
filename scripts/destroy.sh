#!/usr/bin/env bash
# Deletes everything, in reverse order. The database leaves a final snapshot.
set -euo pipefail
source "$(dirname "$0")/config.sh"

read -r -p "Type '$PROJECT' to delete all of its AWS resources: " answer
[[ "$answer" == "$PROJECT" ]] || { echo "Cancelled."; exit 1; }

for layer in monitoring edge app data security network; do
  stack="$PROJECT-$layer"
  aws cloudformation describe-stacks --stack-name "$stack" >/dev/null 2>&1 || continue
  if [[ "$layer" == data ]]; then # buckets must be empty before deletion
    for key in StaticBucketName ArtifactBucketName; do
      bucket="$(output data "$key")"
      if [[ -n "$bucket" && "$bucket" != None ]]; then
        aws s3 rm "s3://$bucket" --recursive --only-show-errors
      fi
    done
  fi
  echo "Deleting $stack ..."
  aws cloudformation delete-stack --stack-name "$stack"
  aws cloudformation wait stack-delete-complete --stack-name "$stack"
done

echo "Done. Snapshots still stored (delete them to stop all charges):"
aws rds describe-db-snapshots --snapshot-type manual \
  --query "DBSnapshots[?DBInstanceIdentifier=='$PROJECT-db'].DBSnapshotIdentifier" --output text
echo "  aws rds delete-db-snapshot --region us-east-1 --db-snapshot-identifier <name>"
