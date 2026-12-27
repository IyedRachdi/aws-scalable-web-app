# shellcheck shell=bash
# Shared settings, sourced by the other scripts. Override with environment variables.
# us-east-1 is required: CloudFront certificates and Route 53 metrics live there.
export AWS_REGION=us-east-1 AWS_DEFAULT_REGION=us-east-1 AWS_PAGER=""
PROJECT="${PROJECT:-scalable-web}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export ROOT

output() { # output <layer> <key>
  aws cloudformation describe-stacks --stack-name "$PROJECT-$1" \
    --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text
}
