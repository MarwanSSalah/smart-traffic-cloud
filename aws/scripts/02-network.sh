#!/usr/bin/env bash
# STEP 2a - VPC, subnets, NAT, security groups, jump server, RDS MySQL
#   MY_IP=$(curl -s https://checkip.amazonaws.com) bash aws/scripts/02-network.sh
# (run in CloudShell; MY_IP = your laptop's public IP for SSH to the jump server)
#
# Layout (us-east-1a / us-east-1b):
#   public  10.20.1.0/24  10.20.2.0/24   ALB, NAT gateway, jump server
#   private 10.20.11.0/24 10.20.12.0/24  ECS Fargate tasks (client, api, worker)
#   data    10.20.21.0/24 10.20.22.0/24  RDS MySQL (no internet route at all)
set -euo pipefail
REGION=${REGION:-us-east-1}; export AWS_DEFAULT_REGION=$REGION
MY_IP=${MY_IP:?set MY_IP=<your laptop public IP>}
AZA=${REGION}a; AZB=${REGION}b
tag() { echo "ResourceType=$1,Tags=[{Key=Name,Value=$2},{Key=Project,Value=SmartTraffic}]"; }
state() { echo "$1" >> ~/tc-ids.env; eval "export $1"; }
: > ~/tc-ids.env

echo "== VPC"
VPC=$(aws ec2 create-vpc --cidr-block 10.20.0.0/16 --tag-specifications "$(tag vpc tc-vpc)" --query Vpc.VpcId --output text)
aws ec2 modify-vpc-attribute --vpc-id $VPC --enable-dns-hostnames
aws ec2 modify-vpc-attribute --vpc-id $VPC --enable-dns-support
state VPC=$VPC

sub() { aws ec2 create-subnet --vpc-id $VPC --cidr-block $1 --availability-zone $2 \
        --tag-specifications "$(tag subnet $3)" --query Subnet.SubnetId --output text; }
PUB_A=$(sub 10.20.1.0/24 $AZA tc-public-a);   PUB_B=$(sub 10.20.2.0/24 $AZB tc-public-b)
PRV_A=$(sub 10.20.11.0/24 $AZA tc-private-a); PRV_B=$(sub 10.20.12.0/24 $AZB tc-private-b)
DB_A=$(sub 10.20.21.0/24 $AZA tc-data-a);     DB_B=$(sub 10.20.22.0/24 $AZB tc-data-b)
for s in PUB_A PUB_B PRV_A PRV_B DB_A DB_B; do state $s=${!s}; done
aws ec2 modify-subnet-attribute --subnet-id $PUB_A --map-public-ip-on-launch
aws ec2 modify-subnet-attribute --subnet-id $PUB_B --map-public-ip-on-launch
echo "  subnets: public $PUB_A $PUB_B | private $PRV_A $PRV_B | data $DB_A $DB_B"

echo "== Internet gateway + public route table"
IGW=$(aws ec2 create-internet-gateway --tag-specifications "$(tag internet-gateway tc-igw)" --query InternetGateway.InternetGatewayId --output text)
aws ec2 attach-internet-gateway --internet-gateway-id $IGW --vpc-id $VPC
state IGW=$IGW
RT_PUB=$(aws ec2 create-route-table --vpc-id $VPC --tag-specifications "$(tag route-table tc-public-rt)" --query RouteTable.RouteTableId --output text)
aws ec2 create-route --route-table-id $RT_PUB --destination-cidr-block 0.0.0.0/0 --gateway-id $IGW >/dev/null
aws ec2 associate-route-table --route-table-id $RT_PUB --subnet-id $PUB_A >/dev/null
aws ec2 associate-route-table --route-table-id $RT_PUB --subnet-id $PUB_B >/dev/null
state RT_PUB=$RT_PUB

echo "== NAT gateway (private subnets -> internet for ECR/SQS/SNS). COSTS ~\$1/day - deleted by cleanup.sh"
EIP=$(aws ec2 allocate-address --domain vpc --tag-specifications "$(tag elastic-ip tc-nat-eip)" --query AllocationId --output text)
state EIP=$EIP
NAT=$(aws ec2 create-nat-gateway --subnet-id $PUB_A --allocation-id $EIP --tag-specifications "$(tag natgateway tc-nat)" --query NatGateway.NatGatewayId --output text)
state NAT=$NAT
aws ec2 wait nat-gateway-available --nat-gateway-ids $NAT
RT_PRV=$(aws ec2 create-route-table --vpc-id $VPC --tag-specifications "$(tag route-table tc-private-rt)" --query RouteTable.RouteTableId --output text)
aws ec2 create-route --route-table-id $RT_PRV --destination-cidr-block 0.0.0.0/0 --nat-gateway-id $NAT >/dev/null
aws ec2 associate-route-table --route-table-id $RT_PRV --subnet-id $PRV_A >/dev/null
aws ec2 associate-route-table --route-table-id $RT_PRV --subnet-id $PRV_B >/dev/null
state RT_PRV=$RT_PRV
RT_DB=$(aws ec2 create-route-table --vpc-id $VPC --tag-specifications "$(tag route-table tc-data-rt)" --query RouteTable.RouteTableId --output text)
aws ec2 associate-route-table --route-table-id $RT_DB --subnet-id $DB_A >/dev/null
aws ec2 associate-route-table --route-table-id $RT_DB --subnet-id $DB_B >/dev/null
state RT_DB=$RT_DB

echo "== Security groups (each tier only accepts traffic from the tier in front of it)"
sg() { aws ec2 create-security-group --vpc-id $VPC --group-name $1 --description "$2" \
       --tag-specifications "$(tag security-group $1)" --query GroupId --output text; }
SG_ALB=$(sg tc-alb-sg "ALB - HTTP/HTTPS (locked to Cloudflare in step 4)")
SG_CLIENT=$(sg tc-client-sg "Client tasks - 80 from ALB only")
SG_API=$(sg tc-api-sg "API tasks - 8000 from ALB and jump only")
SG_WORKER=$(sg tc-worker-sg "Worker tasks - no inbound")
SG_JUMP=$(sg tc-jump-sg "Jump server - SSH from admin IP and EC2 Instance Connect")
SG_DB=$(sg tc-db-sg "RDS - 3306 from api, worker, jump only")
for s in SG_ALB SG_CLIENT SG_API SG_WORKER SG_JUMP SG_DB; do state $s=${!s}; done
ing() { aws ec2 authorize-security-group-ingress --group-id $1 --ip-permissions "$2" >/dev/null; }
ing $SG_ALB    '[{"IpProtocol":"tcp","FromPort":80,"ToPort":80,"IpRanges":[{"CidrIp":"0.0.0.0/0"}]},{"IpProtocol":"tcp","FromPort":443,"ToPort":443,"IpRanges":[{"CidrIp":"0.0.0.0/0"}]}]'
ing $SG_CLIENT "[{\"IpProtocol\":\"tcp\",\"FromPort\":80,\"ToPort\":80,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_ALB\"}]}]"
ing $SG_API    "[{\"IpProtocol\":\"tcp\",\"FromPort\":8000,\"ToPort\":8000,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_ALB\"},{\"GroupId\":\"$SG_JUMP\"}]}]"
EIC_PL=$(aws ec2 describe-managed-prefix-lists --filters Name=prefix-list-name,Values=com.amazonaws.$REGION.ec2-instance-connect --query 'PrefixLists[0].PrefixListId' --output text)
ing $SG_JUMP   "[{\"IpProtocol\":\"tcp\",\"FromPort\":22,\"ToPort\":22,\"IpRanges\":[{\"CidrIp\":\"$MY_IP/32\",\"Description\":\"admin laptop\"}],\"PrefixListIds\":[{\"PrefixListId\":\"$EIC_PL\",\"Description\":\"EC2 Instance Connect\"}]}]"
ing $SG_DB     "[{\"IpProtocol\":\"tcp\",\"FromPort\":3306,\"ToPort\":3306,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_API\"},{\"GroupId\":\"$SG_WORKER\"},{\"GroupId\":\"$SG_JUMP\"}]}]"

echo "== Jump server (bastion)"
aws ec2 create-key-pair --key-name tc-key --key-type ed25519 --query KeyMaterial --output text > ~/tc-key.pem 2>/dev/null \
  && chmod 400 ~/tc-key.pem && echo "  key saved to ~/tc-key.pem (download it from CloudShell: Actions > Download file)" || echo "  key tc-key exists"
AMI=$(aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 --query Parameter.Value --output text)
JUMP=$(aws ec2 run-instances --image-id $AMI --instance-type t3.micro --key-name tc-key \
  --subnet-id $PUB_A --security-group-ids $SG_JUMP --metadata-options HttpTokens=required \
  --block-device-mappings '[{"DeviceName":"/dev/xvda","Ebs":{"VolumeSize":8,"Encrypted":true,"VolumeType":"gp3"}}]' \
  --user-data '#!/bin/bash
dnf install -y mariadb105 nc' \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=tc-jump},{Key=Role,Value=jump},{Key=Project,Value=SmartTraffic}]" \
  --query 'Instances[0].InstanceId' --output text)
state JUMP=$JUMP

echo "== RDS MySQL (private data subnets, encrypted, password in Secrets Manager). Takes ~10 min"
aws rds create-db-subnet-group --db-subnet-group-name tc-db-subnets --db-subnet-group-description "data tier" \
  --subnet-ids $DB_A $DB_B >/dev/null
aws rds create-db-instance --db-instance-identifier tc-db --engine mysql --engine-version 8.0 \
  --db-instance-class db.t3.micro --allocated-storage 20 --storage-type gp3 --storage-encrypted \
  --master-username admin --manage-master-user-password --db-name traffic \
  --db-subnet-group-name tc-db-subnets --vpc-security-group-ids $SG_DB --no-publicly-accessible \
  --backup-retention-period 1 --no-multi-az --no-deletion-protection \
  --enable-cloudwatch-logs-exports error --tags Key=Project,Value=SmartTraffic >/dev/null
aws ec2 wait instance-running --instance-ids $JUMP
JUMP_IP=$(aws ec2 describe-instances --instance-ids $JUMP --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
echo "  jump server: $JUMP  public IP $JUMP_IP"
echo "  waiting for RDS..."
aws rds wait db-instance-available --db-instance-identifier tc-db
echo "  RDS endpoint: $(aws rds describe-db-instances --db-instance-identifier tc-db --query 'DBInstances[0].Endpoint.Address' --output text)"
echo "IDs saved in ~/tc-ids.env. Done."
