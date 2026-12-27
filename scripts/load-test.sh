#!/usr/bin/env bash
# Keeps every instance's CPU busy for 10 minutes to trigger Auto Scaling.
# Uses SSM Run Command, so no SSH access or public endpoint is needed.
set -euo pipefail
source "$(dirname "$0")/config.sh"

# shellcheck disable=SC2016 # expands on the instances, not here
aws ssm send-command --document-name AWS-RunShellScript \
  --comment "Auto Scaling demo" \
  --targets "Key=tag:Name,Values=$PROJECT-app" \
  --parameters '{"commands":["for i in $(seq $(nproc)); do timeout 600 yes > /dev/null & done; wait; true"]}' \
  --query Command.CommandId --output text

echo "Load started. Watching the group (Ctrl+C to stop watching) ..."
# shellcheck disable=SC2016 # backticks are JMESPath literals
while true; do
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$(output app AsgName)" \
    --query 'AutoScalingGroups[0].[DesiredCapacity,length(Instances[?LifecycleState==`InService`])]' \
    --output text | awk -v t="$(date +%T)" '{print t "  desired=" $1 "  in service=" $2}'
  sleep 30
done
