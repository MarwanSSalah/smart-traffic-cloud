#!/usr/bin/env bash
# STEP 4 (Zero Trust) - close every path around Cloudflare.
#   ORIGIN_SECRET=<long random string, same as the Cloudflare Transform Rule> OPS_HOST=ops.<domain> bash tools/lock-origin.sh
#
# Layer 1 (network): ALB security group accepts 80/443 ONLY from Cloudflare IP ranges.
# Layer 2 (app):     ALB forwards ONLY requests carrying X-Origin-Secret; everything else -> 403.
set -euo pipefail
REGION=${REGION:-us-east-1}; export AWS_DEFAULT_REGION=$REGION
source ~/tc-ids.env
ORIGIN_SECRET=${ORIGIN_SECRET:?set ORIGIN_SECRET (same value as in the Cloudflare transform rule)}
OPS_HOST=${OPS_HOST:?set OPS_HOST=ops.<your-domain> (dashboard hostname served by the Cloudflare Tunnel)}

echo "== Layer 1: Cloudflare IP prefix list on the ALB security group"
PL=$(aws ec2 describe-managed-prefix-lists --filters Name=prefix-list-name,Values=tc-cloudflare-v4 --query 'PrefixLists[0].PrefixListId' --output text)
if [ "$PL" = "None" ]; then
  PL=$(aws ec2 create-managed-prefix-list --prefix-list-name tc-cloudflare-v4 --address-family IPv4 --max-entries 20 \
       --query PrefixList.PrefixListId --output text)
  sleep 5
  ENTRIES=$(curl -s https://www.cloudflare.com/ips-v4 | sed 's/.*/Cidr=&,Description=cloudflare/' | tr '\n' ' ')
  aws ec2 modify-managed-prefix-list --prefix-list-id $PL --current-version 1 --add-entries $ENTRIES >/dev/null
  echo "PL_CF=$PL" >> ~/tc-ids.env
fi
for port in 80 443; do
  aws ec2 authorize-security-group-ingress --group-id $SG_ALB --ip-permissions \
    "[{\"IpProtocol\":\"tcp\",\"FromPort\":$port,\"ToPort\":$port,\"PrefixListIds\":[{\"PrefixListId\":\"$PL\",\"Description\":\"Cloudflare only\"}]}]" >/dev/null 2>&1 || true
  aws ec2 revoke-security-group-ingress --group-id $SG_ALB --protocol tcp --port $port --cidr 0.0.0.0/0 >/dev/null 2>&1 || true
done
echo "  ALB now reachable only from Cloudflare ($PL)"

echo "== Layer 2: secret header check on the ALB listener"
L=${L443:-$L80}
aws elbv2 modify-listener --listener-arn $L \
  --default-actions 'Type=fixed-response,FixedResponseConfig={StatusCode=403,ContentType=text/plain,MessageBody=Direct origin access denied - use Cloudflare}' >/dev/null
for arn in $(aws elbv2 describe-rules --listener-arn $L --query 'Rules[?!IsDefault].RuleArn' --output text); do
  aws elbv2 delete-rule --rule-arn $arn
done
cat > /tmp/hdr.json <<EOF
[{"Field":"http-header","HttpHeaderConfig":{"HttpHeaderName":"X-Origin-Secret","Values":["$ORIGIN_SECRET"]}},
 {"Field":"host-header","HostHeaderConfig":{"Values":["$OPS_HOST"]}}]
EOF
cat > /tmp/api.json <<EOF
[{"Field":"http-header","HttpHeaderConfig":{"HttpHeaderName":"X-Origin-Secret","Values":["$ORIGIN_SECRET"]}},
 {"Field":"path-pattern","PathPatternConfig":{"Values":["/api/*"]}}]
EOF
aws elbv2 create-rule --listener-arn $L --priority 10 --conditions file:///tmp/api.json --actions Type=forward,TargetGroupArn=$TG_API >/dev/null
aws elbv2 create-rule --listener-arn $L --priority 20 --conditions file:///tmp/hdr.json --actions Type=forward,TargetGroupArn=$TG_CLIENT >/dev/null
rm -f /tmp/hdr.json /tmp/api.json
echo "  rules: [secret + /api/*] -> api, [secret + host $OPS_HOST] -> dashboard, everything else -> 403"
echo
echo "Test (should time out - direct ALB is blocked):  curl -m 8 -s http://$ALB_DNS/api/health; echo exit=\$?"
