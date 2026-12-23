# RUNBOOK - Smart City Traffic & Automated Violation Processing (Topic 6)

Follow the steps in order. Every 📸 line is a screenshot for the Word guide.
Save screenshots with the ID as the file name (e.g. `S1-03.png`) so they can be put in the right place.

Region: **us-east-1** for everything on AWS.

---

## 0. Before you start (1 hour)

| Need | How |
|---|---|
| AWS account + IAM admin user | Lab 1. Sign in as the admin user, **never root** after Step 1.1 |
| Domain on Cloudflare (Free plan) | Lab 7 Step 3. Nameservers must show **Active** |
| GitHub account | new repo `smart-traffic-cloud` |
| Laptop tools | Git, Python 3.11+, (bonus) Terraform, Azure CLI, gcloud |
| Azure for Students + GCP free trial | only for the multi-cloud bonus |

### Cost while running (≈ $0.16/hour ≈ $4/day)
| Item | ~$/hour |
|---|---|
| NAT gateway | 0.045 |
| ALB | 0.023 |
| Fargate 6 tasks (0.25 vCPU / 0.5 GB, workers on Spot) | 0.05 |
| RDS db.t3.micro | 0.017 (free tier if eligible) |
| Jump server t3.micro | 0.010 |
| Public IPv4 addresses (~4) | 0.020 |

**Plan to build, test, screenshot and delete within 2–3 days.** `tools/cleanup.sh` removes everything.

---

## STEP 1 - Role-based permissions & least-privilege IAM (2 h)

### 1.1 Secure the account (console)
1. As root: IAM → Security recommendations → add **MFA on root**. Sign out of root.
   📸 **S1-01** root MFA active
2. Sign in as your IAM admin user (group `Admins`, Lab 1).

### 1.2 Budget alert (console)
Billing and Cost Management → Budgets → Create budget → **Customize** → Cost budget
- Name `SmartTraffic-Budget`, Monthly, amount **$15**
- Alerts: 50% actual, 80% actual, 100% **forecasted** → your email
📸 **S1-02** budget with 3 alert thresholds

### 1.3 Get the code into CloudShell
Open **CloudShell** (top bar icon). Upload the zip (Actions → Upload file), then:
```bash
unzip smart-traffic-cloud.zip && cd smart-traffic-cloud
bash tools/configure.sh          # asks for your GitHub repo: type owner/smart-traffic-cloud
```

### 1.4 Create groups, users, roles
```bash
bash aws/scripts/01-iam.sh
cat ~/tc-user-passwords.txt      # temporary passwords for the 5 users
```
Team roles (from the case study):

| Group | User | Can do | Cannot do |
|---|---|---|---|
| TC-Frontend | frontend-dev1 | push/pull `tc-client` image, deploy `tc-client-svc`, read client logs | DB, S3 evidence, server image, jump server |
| TC-Backend (Processing & Ticketing + Ingestion) | backend-dev1 | `tc-server` image, deploy api/worker, SQS queues, SNS citations | DB admin, S3 evidence, client |
| TC-DBA | dba1 | RDS `tc-db`, DB secret, **jump server only** (EC2 Instance Connect) | ECR, ECS deploy, S3 |
| TC-Evidence (Evidence Storage) | evidence-admin1 | evidence + assets buckets, lifecycle rules | ECS, RDS, SQS |
| TC-Operator (Traffic Operator) | traffic-operator1 | CloudWatch dashboards/logs, change **retention** lifecycle | **read violation photos (explicit Deny)**, deploy |

CI/CD uses role `tc-github-actions-role` via **OIDC** → no access keys anywhere.

📸 **S1-03** IAM → User groups (5 groups) 📸 **S1-04** one group's Permissions tab
📸 **S1-05** IAM → Policies filtered `TC-` 📸 **S1-06** TC-DBAPolicy JSON (shows the `Role=jump` condition)
📸 **S1-07** IAM → Roles filtered `tc-` 📸 **S1-08** Identity providers → token.actions.githubusercontent.com
📸 **S1-09** Account settings → password policy (15 chars)

### 1.5 Allowed vs denied tests
Do these **after Step 2** (the resources must exist). Sign in with each user in a private/incognito window
(`https://<account-id>.signin.aws.amazon.com/console`). Each user must change the temp password at first login.

| ID | User | Action | Expected |
|---|---|---|---|
| S1-10 | frontend-dev1 | ECR → tc-client → images | ✅ list shown |
| S1-11 | frontend-dev1 | ECR → tc-server → images | ❌ not authorized |
| S1-12 | frontend-dev1 | RDS → Databases | ❌ not authorized |
| S1-13 | backend-dev1 | SQS → tc-violations → Send and receive messages | ✅ |
| S1-14 | backend-dev1 | S3 → tc-evidence-… → open | ❌ access denied |
| S1-15 | dba1 | EC2 → tc-jump → Connect → EC2 Instance Connect | ✅ shell opens |
| S1-16 | dba1 | Secrets Manager → rds!db-… → Retrieve secret value | ✅ |
| S1-17 | dba1 | ECS → tc-api-svc → Update service | ❌ not authorized |
| S1-18 | evidence-admin1 | S3 → tc-evidence → Management → lifecycle rule | ✅ |
| S1-19 | traffic-operator1 | CloudWatch → Dashboards → SmartTraffic-Operations | ✅ |
| S1-20 | traffic-operator1 | S3 → tc-evidence → open photos | ❌ denied (photos are private, explicit Deny on GetObject) |

Optional CLI proof (in that user's CloudShell, no keys needed):
```bash
aws rds describe-db-instances    # frontend-dev1 -> AccessDenied
```

---

## STEP 2 - Cloud architecture & mock applications (3 h, mostly waiting)

Architecture: edge cameras → **Cloudflare** (WAF, DDoS, Access) → **ALB** (public subnets) →
**ECS Fargate** client + API (private subnets) → **SQS** → worker tasks → **RDS MySQL** (data subnets) + **S3** evidence + **SNS** citations.
**Jump server** in a public subnet is the only admin path to the DB and the internal servers.

### 2.1 Managed services
```bash
OPS_EMAIL=you@example.com bash aws/scripts/03-services.sh
```
**Confirm the 2 SNS emails** in your inbox.
📸 **S2-01** S3 bucket list 📸 **S2-02** tc-evidence → Properties (encryption, versioning) + Management (lifecycle)
📸 **S2-03** SQS list (queue + DLQ) 📸 **S2-04** SNS subscriptions **Confirmed**

### 2.2 Network, jump server, database (~15 min)
```bash
MY_IP=<your laptop public IP from whatismyip.com> bash aws/scripts/02-network.sh
```
📸 **S2-05** VPC → Resource map of `tc-vpc` (best single picture of the network)
📸 **S2-06** Subnets list 📸 **S2-07** Route tables (public → IGW, private → NAT, data → local only)
📸 **S2-08** Security groups (inbound rules of tc-db-sg: only from api/worker/jump SGs)
📸 **S2-09** RDS tc-db: Connectivity (Publicly accessible = No, encrypted)

### 2.3 Fill in the DB endpoint, build images
```bash
bash tools/configure.sh
bash tools/push-images.sh
```
📸 **S2-10** ECR tc-server image with scan results

### 2.4 Load the database from the jump server
EC2 → tc-jump → Connect → **EC2 Instance Connect** → Connect. Get the password: Secrets Manager → `rds!db-…` → Retrieve secret value.
```bash
ENDPOINT=<tc-db endpoint>
nano schema.sql                  # paste the whole content of db/schema_mysql.sql, Ctrl+O, Enter, Ctrl+X
mysql -h $ENDPOINT -u admin -p < schema.sql
mysql -h $ENDPOINT -u admin -p -e "USE traffic; SELECT COUNT(*) FROM vehicles; SELECT * FROM vehicles LIMIT 5;"
```
📸 **S2-11** jump server → MySQL showing 40 vehicles

### 2.5 HTTPS certificate (ACM) for the ALB
ACM → Request → Public certificate → domain `*.<your-domain>` + `<your-domain>` → DNS validation.
Copy the CNAME into Cloudflare DNS (**DNS only / grey cloud**). Wait for **Issued** (~5 min).
📸 **S2-12** ACM certificate Issued

### 2.6 ECS cluster, ALB, services
```bash
CERT_ARN=<certificate ARN> bash aws/scripts/04-ecs.sh
```
📸 **S2-13** ECS → tc-cluster → Services (3 services, 2/2 running each)
📸 **S2-14** Tasks list spread over 2 AZs 📸 **S2-15** Target groups → Targets **healthy**
📸 **S2-16** ALB → Listeners and rules (`/api/*` → api)

### 2.7 Cloudflare DNS (needed to browse with the valid certificate)
Cloudflare → DNS → add two **CNAME** records, **Proxied (orange)**:
`traffic` → `<ALB DNS name>` and `ops` → `<ALB DNS name>`.
SSL/TLS → Overview → **Full (strict)**; Edge Certificates → **Always Use HTTPS** On, **Min TLS 1.2**.

### 2.8 Connectivity proof
From the **jump server**:
```bash
nc -zv $ENDPOINT 3306                                    # DB reachable only from inside
curl -s http://<private IP of an api task>:8000/api/health  # ECS → Tasks → task → Private IP
```
From your **laptop**:
```bash
curl -s https://traffic.<domain>/api/health
pip install requests pillow kyber-py cryptography
python tools/edge_simulator.py --url https://traffic.<domain> -n 20
nc -zv -w 5 <RDS endpoint> 3306      # times out: DB not on the internet
```
Open `https://ops.<domain>` → dashboard fills with tickets. Click **Send 10**: "API task" changes → load balancing.
📸 **S2-17** jump: nc + curl to private API 📸 **S2-18** laptop: simulator output
📸 **S2-19** dashboard with tickets 📸 **S2-20** citation email from SNS 📸 **S2-21** RDS not reachable from laptop

### 2.9 Bonus: Lambda + S3
```bash
bash aws/scripts/05-lambda.sh
```
Send a few violations again (simulator). RED_LIGHT ones → alert email.
📸 **B1-01** Lambda function + S3 trigger diagram 📸 **B1-02** S3 evidence/ folder with photos
📸 **B1-03** alert email 📸 **B1-04** Lambda Monitor tab / log 📸 **B1-05** dashboard logo loaded from S3 assets bucket (DevTools Network tab showing `s3.amazonaws.com`)

---

## STEP 3 - CI/CD with GitHub Actions (2 h)

1. Create GitHub repo `smart-traffic-cloud`, then on your laptop:
```bash
cd smart-traffic-cloud && git init && git add . && git commit -m "Smart traffic platform"
git branch -M main && git remote add origin https://github.com/<owner>/smart-traffic-cloud.git
```
2. GitHub → Settings → Environments → **New environment** `production` (optional: required reviewer = you).
3. Settings → Secrets and variables → Actions:
   - **Secret** `AWS_ROLE_ARN` = `arn:aws:iam::<account-id>:role/tc-github-actions-role`
   - **Variable** `APP_URL` = `https://traffic.<domain>`
4. `git push -u origin main` → Actions tab: **test** then **deploy** run.
📸 **S3-01** workflow file 📸 **S3-02** run graph (test → deploy, green)
📸 **S3-03** test job log: 9 pytest PASSED + SMOKE TEST PASSED 📸 **S3-04** run Summary (test table)
📸 **S3-05** deploy log: "LIVE VERSION = <sha>" 📸 **S3-06** ECS service Deployments tab (new revision)
5. **Pull request flow**:
```bash
git checkout -b feature/title
# edit app/client/html/index.html: change "Control Center" title text
git commit -am "Update dashboard title" && git push -u origin feature/title
```
Open PR → only **test** runs 📸 **S3-07**. Merge PR → **test + deploy** run 📸 **S3-08**. Refresh dashboard → new title 📸 **S3-09**.
6. **Failing test blocks deploy** (strong evidence): on a branch, break `FINES_EGP` in `db.py` (e.g. SPEEDING: 1), push + PR →
test fails, deploy never runs 📸 **S3-10**. Close the PR without merging.

---

## STEP 4 - Zero-Trust protections on Cloudflare (3 h)

### 4.1 Lock the origin (no way around Cloudflare)
1. Cloudflare → Rules → **Transform Rules** → Modify Request Header → Create:
   name `origin-secret`, all incoming requests, **Set static** `X-Origin-Secret` = a long random string
   (generate: `openssl rand -hex 24`).
2. CloudShell:
```bash
ORIGIN_SECRET=<same string> OPS_HOST=ops.<domain> bash tools/lock-origin.sh
```
3. Test:
```bash
curl -m 8 -s https://<ALB DNS>/api/health; echo "exit=$?"     # exit=28 timeout (SG allows only Cloudflare)
curl -s https://traffic.<domain>/api/health                     # 200 through Cloudflare
curl -s https://traffic.<domain>/api/whoami                     # shows cf_connecting_ip + cf_ray
curl -s -o /dev/null -w '%{http_code}\n' https://traffic.<domain>/   # 403: dashboard only on ops host
```
📸 **S4-01** transform rule 📸 **S4-02** ALB SG inbound = Cloudflare prefix list only
📸 **S4-03** ALB rules (secret header) 📸 **S4-04** the 4 curl results

### 4.2 WAF
Baseline first: `bash tools/attacks.sh https://traffic.<domain>` 📸 **S4-05** (before)
Security → WAF:
- **Managed rules**: Cloudflare Free Managed Ruleset **On**
- **Custom rules** (Edit expression):

| Name | Expression | Action |
|---|---|---|
| block-sqli | `(lower(url_decode(http.request.uri.query)) contains "union select") or (lower(url_decode(http.request.uri.query)) contains "' or 1=1")` | Block |
| block-xss-traversal | `(lower(url_decode(http.request.uri.query)) contains "<script") or (url_decode(http.request.uri.query) contains "../")` | Block |
| block-scanners | `(lower(http.user_agent) contains "sqlmap") or (lower(http.user_agent) contains "nikto")` | Block |
| api-methods-only | `(http.host eq "traffic.<domain>" and not http.request.method in {"GET" "POST"})` | Block |
| admin-geo | `(http.request.uri.path eq "/admin" and ip.src.country ne "EG")` | Managed Challenge |

- Security → Bots → **Block AI bots** On (keep *Bot Fight Mode* **Off**, it can block the GitHub smoke test).
- **Rate limiting rules**:
  - `login-bruteforce`: `http.request.uri.path eq "/api/login" and http.request.method eq "POST"` → 5 req / 10 s per IP → Block 10 s
  - `ingest-flood`: `http.request.uri.path eq "/api/violations"` → 50 req / 10 s per IP → Block 10 s

Run `bash tools/attacks.sh https://traffic.<domain>` again 📸 **S4-06** (after: 403s and 429s)
📸 **S4-07** custom rules list 📸 **S4-08** rate limit rules 📸 **S4-09** Security → Events showing blocks

### 4.3 DDoS protection
No real flood (against the rules). Show it is active:
Security → DDoS → **HTTP DDoS attack protection** (always on, managed ruleset) 📸 **S4-10**
Security → Settings → Security level + show **I'm Under Attack** switch 📸 **S4-11**
The `ingest-flood` rate limit from 4.2 = your L7 flood test: `python tools/edge_simulator.py --url https://traffic.<domain> -n 80 --rate 40 --no-photo` → 429s appear 📸 **S4-12**

### 4.4 Agent-based protection (Cloudflare Zero Trust + WARP agent)
1. Cloudflare dashboard → **Zero Trust** → choose a team name, Free plan.
2. Settings → WARP Client → **Device enrollment permissions** → Allow your email.
3. Install the **Cloudflare One / WARP** agent on your laptop → Preferences → Account → Login to Cloudflare Zero Trust → team name → email code. Mode: **Gateway with WARP**.
4. Settings → Network → **Proxy** On (TCP). Settings → WARP Client → Device posture → add **WARP** check.
5. Access → Applications → Add → **Self-hosted**: `ops.<domain>`.
   Policy `operators`: Action Allow, Include **Emails** = your email, **Require** → Device posture **WARP**.
   Identity: One-time PIN.
6. Gateway → Firewall policies → DNS → block **Security risks** category (protects operator devices).

Tests:
- WARP **off** → open `https://ops.<domain>` → **blocked** 📸 **S4-13**
- WARP **on** → email PIN → dashboard opens 📸 **S4-14**
- Zero Trust → Logs → Access (allowed + blocked) 📸 **S4-15**; My Team → Devices (your laptop) 📸 **S4-16**
- Gateway → DNS logs blocked domain (e.g. test `malware.testcategory.com`) 📸 **S4-17**

The dashboard calls `/api/*` on the `ops` host, so it works through Access. Edge cameras use the `traffic` host (WAF + rate limits).

### 4.5 Post-quantum TLS (supports the PQ bonus)
Chrome → `https://traffic.<domain>` → DevTools → **Security** tab → Connection: key exchange **X25519MLKEM768**
(Cloudflare uses post-quantum key agreement to the browser by default). 📸 **B3-03**

---

## STEP 5 - Monitoring, failure recovery, clean up (2 h)

### 5.1 Dashboard and alarms
```bash
bash tools/configure.sh
bash aws/scripts/06-monitoring.sh
```
Send traffic from your laptop for ~5 minutes:
```bash
python tools/edge_simulator.py --url https://traffic.<domain> -n 300 --rate 1
```
📸 **S5-01** CloudWatch dashboard SmartTraffic-Operations (all graphs with data)
📸 **S5-02** Logs Insights on `/ecs/tc-api`: `fields @timestamp, @message | filter @message like /"event": "http"/ | limit 20`
📸 **S5-03** Container Insights (ECS) 📸 **S5-04** Alarms list (OK state) 📸 **S5-05** Cloudflare → Analytics → Traffic

### 5.2 Design-for-failure tests
```bash
APP_URL=https://traffic.<domain> bash tools/chaos.sh 1   # kill API task: requests keep returning 200
APP_URL=https://traffic.<domain> bash tools/chaos.sh 2   # all workers down: queue grows, then drains to 0
bash tools/chaos.sh 3                                    # poison message ends in the DLQ
```
📸 **S5-06** test 1 output + ECS events "started 1 tasks" 📸 **S5-07** test 2 output (queue 15 → 0)
📸 **S5-08** dashboard ticket count went up by 15 (nothing lost) 📸 **S5-09** test 3: DLQ depth 1 + alarm email `tc-dlq-not-empty`

### 5.3 Clean up (do it the same day you finish screenshots)
```bash
bash tools/cleanup.sh --iam
```
Cloudflare: delete the `traffic`/`ops` DNS records and the Access application. Delete the GitHub secret.
📸 **S5-10** cleanup output "Leftover check" all 0
📸 **S5-11** ECS clusters empty, 📸 **S5-12** EC2 instances terminated, 📸 **S5-13** RDS empty, 📸 **S5-14** VPC list (only default)
📸 **S5-15** Billing → Bills next day

---

## BONUS 2 - Multi-cloud IaC: AWS + Azure + GCP (3–4 h)
On your laptop:
```bash
az login && az account show --query id -o tsv
gcloud auth application-default login && gcloud config set project <project-id>
gcloud services enable compute.googleapis.com storage.googleapis.com
aws configure sso   # or use your admin user's short-lived credentials
cd iac/multicloud && cp terraform.tfvars.example terraform.tfvars   # fill it in
terraform init && terraform fmt -check && terraform validate
terraform plan -out tc.plan && terraform apply tc.plan
```
Wait 2–3 minutes for the VMs to boot, then open the 3 URLs from the output.
📸 **B2-01** `terraform plan` summary 📸 **B2-02** `terraform apply` "Apply complete" + outputs
📸 **B2-03/04/05** the edge-node page on AWS, Azure, GCP 📸 **B2-06** each cloud console showing the VM + bucket
Then `terraform destroy` 📸 **B2-07**

## BONUS 3 - Post-quantum decryption
```bash
python tools/edge_simulator.py --url https://traffic.<domain> -n 5 --pq
```
📸 **B3-01** simulator output (kem_ct=1088B, 201) 📸 **B3-02** dashboard rows with 🔒PQ
📸 **B3-04** CloudWatch log `pq_decrypted` with decrypt_ms 📸 **B3-05** Secrets Manager `tc/pq-keys` (value hidden)
📸 **B3-06** pytest `test_post_quantum_tamper_detected` PASSED (tampered ciphertext rejected)

---

## Pricing calculator (for the CAPEX/OPEX slide)
Go to https://calculator.aws → Create estimate → us-east-1. Add **production size** services:

| Service | Settings |
|---|---|
| Amazon ECS on Fargate | 10 tasks, 1 vCPU, 2 GB, 730 h/month (API + workers) |
| Application Load Balancer | 1 ALB, 2 TB processed/month, 50 new connections/s |
| Amazon RDS for MySQL | db.r6g.large, **Multi-AZ**, 500 GB gp3, 7-day backup |
| Amazon S3 Standard | 20 TB evidence photos; Glacier Instant Retrieval 100 TB |
| Amazon SQS | 300 million requests/month |
| Amazon SNS | 3 million email + 3 million SMS notifications (or set SMS to 0 if too expensive and note it) |
| NAT Gateway | 2 (one per AZ), 2 TB processed |
| AWS Lambda | 30 million requests, 128 MB, 200 ms |
| Amazon CloudWatch | 50 GB logs, 1 dashboard, 10 alarms |
| EC2 (jump server) | t3.micro |

Save → **Share** → copy the public link with a screenshot of the monthly + 12-month total 📸 **P-01**.

---

