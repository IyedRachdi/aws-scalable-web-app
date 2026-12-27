#!/usr/bin/env bash
# Forces the Multi-AZ database onto its standby and measures the outage.
set -euo pipefail
source "$(dirname "$0")/config.sh"

url="$(output edge Url)/ready"
db="$(output data DbInstanceId)"
zone() { aws rds describe-db-instances --db-instance-identifier "$db" \
  --query 'DBInstances[0].AvailabilityZone' --output text; }

echo "Primary is in $(zone). Forcing failover ..."
aws rds reboot-db-instance --db-instance-identifier "$db" --force-failover >/dev/null

down=0 start=$SECONDS
while (( SECONDS - start < 300 )); do
  code="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$url" || true)"
  echo "$(date +%T)  /ready -> $code"
  if [[ "$code" != 200 && $down -eq 0 ]]; then down=$SECONDS; fi
  if [[ "$code" == 200 && $down -ne 0 ]]; then
    echo "Recovered after about $((SECONDS - down)) seconds."; break
  fi
  sleep 2
done
echo "The primary zone shown by RDS can take a few minutes to update. Now: $(zone)"
