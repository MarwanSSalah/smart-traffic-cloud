# Smart City Traffic & Automated Violation Processing

ECE4307 Cloud Computing - Final Project (Topic 6, Municipal Traffic Authority).
Cloud type: **Public cloud (AWS)** · Service model: **PaaS** (ECS Fargate, RDS, SQS, SNS, S3, Lambda) ·
Virtualization layer: **Docker containers on AWS Fargate (Firecracker micro-VMs)**.

```mermaid
flowchart LR
  cam[Edge cameras] --> waf[Cloudflare WAF, DDoS, rate limit]
  op[Traffic operator] --> tun[Cloudflare Tunnel]
  waf --> alb[Load balancer]
  subgraph vpc[AWS VPC, 2 zones]
    alb --> api[API on Fargate]
    agent[Jump server + tunnel agent] --> web[Dashboard on Fargate]
    agent --> api
    worker[Worker on Fargate] --> db[(RDS MySQL)]
    api --> db
  end
  agent -. outgoing connection .-> tun
  api --> s3[S3 evidence] --> fn[Lambda alert]
  api --> sqs[SQS queue + DLQ] --> worker --> sns[SNS emails]
```

## What it does
Roadside edge cameras send violation events (plate, type, speed, cropped plate photo) to the cloud.
The API stores the photo in S3 and queues the event in SQS. Stateless worker containers check the plate
in the vehicle registry (RDS MySQL), create a ticket and publish the citation to SNS (SMS/email to the driver).
Traffic operators watch the live dashboard through a Cloudflare Tunnel.

| Mock app | Code | Runs on |
|---|---|---|
| Client (operator dashboard) | `app/client` | ECS Fargate `tc-client-svc` |
| Server (violation API) | `app/server/app.py` | ECS Fargate `tc-api-svc` |
| Worker (processing & ticketing) | `app/server/worker.py` | ECS Fargate Spot `tc-worker-svc` |
| Database (vehicle registry + tickets) | `db/schema_mysql.sql` | Amazon RDS MySQL `tc-db` |
| Edge camera | `tools/edge_simulator.py` | your laptop |

## Repo map
```
app/server        Flask API + SQS worker + ML-KEM decryption + pytest smoke tests
app/client        nginx dashboard
db/               MySQL schema + 40 seeded vehicles
iam/policies      least-privilege IAM policies (5 team roles, ECS/Lambda roles, GitHub OIDC)
aws/scripts       01-iam, 02-network, 03-services, 04-ecs, 05-lambda, 06-monitoring (run in CloudShell)
aws/ecs           task definitions      aws/lambda   S3 -> Lambda alert     aws/cloudwatch  dashboard
.github/workflows CI/CD: test -> build -> ECR -> ECS -> post-deploy smoke test
iac/multicloud    Terraform for AWS, Azure and GCP (AWS and GCP were deployed, Azure code is validated only)
tools/            configure, push images, lock origin, attacks test, chaos tests, cleanup
```

## Run locally
```bash
docker compose up --build        # http://localhost:8080
python tools/edge_simulator.py --url http://localhost:8080 -n 20
python tools/edge_simulator.py --url http://localhost:8080 -n 5 --pq   # post-quantum encrypted
cd app/server && python -m pytest -v tests
```

## Deploy on AWS
Follow **[RUNBOOK.md](RUNBOOK.md)** step by step.
