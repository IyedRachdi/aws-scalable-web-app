# Scalable web application on AWS with ALB and Auto Scaling

A three-tier web application that keeps running when a server, a database or a whole Availability Zone fails, and adds servers by itself when traffic grows. Everything is defined in CloudFormation and deployed with one command.

Graduation project for the AWS Solutions Architect - Associate course (Project 1).

![Architecture diagram](docs/architecture.png)

Editable source: [docs/architecture.drawio](docs/architecture.drawio) (open it in [draw.io](https://app.diagrams.net)).

## How a request travels

1. The user reaches **CloudFront** over HTTPS.
2. `/static/*` is served from the edge cache, filled from a private **S3** bucket that only this distribution can read (Origin Access Control).
3. Everything else goes to the **Application Load Balancer**, where **AWS WAF** filters SQL injection, XSS and other common attacks, and limits each client to 1,000 requests per 5 minutes.
4. The ALB forwards to healthy **EC2** instances on port 8080, in private subnets across two Availability Zones.
5. The app reads its login from **Secrets Manager** and queries **RDS for PostgreSQL** over verified TLS.

The demo app is a small task board (Flask). Its header shows which instance and zone answered, so load balancing and failover are visible.

![Task board](docs/app.png)

## Services used

| Service | Role in this project | Template |
|---|---|---|
| VPC | 6 subnets in 2 AZs, NAT Gateways, NACLs, S3 endpoint, flow logs | `01-network.yaml` |
| Security Groups | CloudFront → ALB → app → database, nothing else | `02-security.yaml` |
| RDS PostgreSQL | Multi-AZ, encrypted, automated backups, managed password | `03-data.yaml` |
| S3 | Static assets and application packages, both private | `03-data.yaml` |
| ALB + WAF | Layer 7 routing, health checks, managed OWASP rules, rate limit | `04-app.yaml` |
| EC2 + Auto Scaling | Launch template, 2 to 6 instances, target tracking and step scaling | `04-app.yaml` |
| Systems Manager | Shell access without SSH, keys or a bastion host | `04-app.yaml` |
| CloudFront | HTTPS, edge caching, real client IP passed to WAF | `05-edge.yaml` |
| Route 53 | End-to-end health check; alias records with a custom domain | `05-edge.yaml` |
| CloudWatch + SNS | Dashboard, 5 alerting alarms, email notifications | `06-monitoring.yaml` |

## Design decisions

| Decision | Why | Trade-off |
|---|---|---|
| One NAT Gateway per AZ | Losing one zone does not cut internet access for the other | Twice the hourly cost; `HA=false` uses one |
| The ALB accepts CloudFront only | The security group allows CloudFront's IP ranges, and a listener rule requires a secret header, so nobody can skip the edge or use another distribution | The ALB cannot be opened directly for debugging |
| `/health` ignores the database, `/ready` checks it | If the ALB check included the database, a failover would make Auto Scaling terminate healthy servers | Database problems are caught by the Route 53 check instead |
| Rate limit uses an `X-Viewer-IP` header | WAF on the ALB only sees CloudFront addresses. A CloudFront Function overwrites the header, so clients cannot fake it | One extra function |
| Target tracking plus step scaling | Target tracking holds average CPU near 50%; the step policy reacts harder above 80% | Two policy types to understand |
| Multi-AZ rather than a read replica | The goal is availability. The standby takes over automatically | The standby serves no reads |
| Password managed by RDS | Never in code or templates, and rotated automatically. The app fetches the new one if a login fails | Small monthly cost per secret |

## Deploy

You need an AWS account and an administrator user (not root). The simplest place to run this is [AWS CloudShell](https://console.aws.amazon.com/cloudshell) in **us-east-1**, where all tools are already installed.

```bash
git clone https://github.com/YOUR-USERNAME/aws-scalable-web-app.git
cd aws-scalable-web-app
ALERT_EMAIL=you@example.com ./scripts/deploy.sh
```

Expect roughly 30 to 45 minutes, mostly RDS and CloudFront. The script prints the website URL at the end. Confirm the email from AWS Notifications to receive alarms. If CloudShell disconnects, run the same command again once the stack in progress has finished.

| Variable | Default | Effect |
|---|---|---|
| `HA` | `true` | `false` uses one NAT Gateway and a Single-AZ database: cheaper, but no failover demo |
| `BACKUP_DAYS` | `7` | Database backup retention |
| `DOMAIN_NAME`, `HOSTED_ZONE_ID` | empty | Use a domain hosted in Route 53, with HTTPS between CloudFront and the ALB |

**If something fails**

- *Backup retention exceeds the free tier maximum*: run again with `BACKUP_DAYS=1`.
- *Account must be verified before adding CloudFront resources*: new accounts sometimes need to open a case with AWS Support. Run the script again afterwards.
- *Service not available on the Free plan*: upgrade the account to the Paid plan. Remaining credits still apply.
- Any other error: open CloudFormation, select the failed stack and read the first `CREATE_FAILED` event.

## Prove that it works

| Test | Command | Expected result |
|---|---|---|
| Load balancing | Refresh the page several times | The instance and zone in the header change |
| WAF | `curl -i "https://YOUR-URL/?id=1%27%20OR%20%271%27=%271"` | `403` |
| Origin protection | Open the ALB DNS name in a browser | Timeout |
| Auto Scaling | `./scripts/load-test.sh` | Group grows above 2 instances, then shrinks after the load ends |
| Self-healing | Terminate one instance in the EC2 console | A replacement starts and the site stays up |
| Database failover | `./scripts/failover-test.sh` | Short interruption, then the data is still there |
| Access without SSH | EC2 console → Connect → Session Manager | A shell, with port 22 closed |

## Cost

With high availability on, the environment costs roughly **$0.20 per hour (about $5 per day)** in us-east-1 with little traffic. The two NAT Gateways are the largest part ($0.09 per hour). This is an estimate; check the [AWS Pricing Calculator](https://calculator.aws) and set a billing budget.

**Delete everything when you finish:**

```bash
./scripts/destroy.sh
```

The database leaves one final snapshot. The script prints its name and the command that deletes it.

## Well-Architected summary

- **Reliability:** two AZs in every tier, automatic replacement of instances, Multi-AZ database, automated backups.
- **Security:** private compute and data, least-privilege IAM role, IMDSv2 only, encryption at rest, WAF, no stored credentials.
- **Performance:** edge caching, scaling on CPU and on requests per target.
- **Cost:** S3 gateway endpoint avoids NAT charges, small burstable instances, scale-in when idle.
- **Operations:** infrastructure as code, rolling updates that stop if a new version fails, dashboard, CI on every push.

## Known limits

- Without a custom domain, traffic from CloudFront to the ALB is HTTP. The browser connection is always HTTPS.
- The task board has no user accounts. Anyone with the URL can edit tasks, so keep it for demos. Amazon Cognito would be the next step.
- The app logs in with the RDS master user. A production version would use a separate database user with fewer rights.
- It runs in one Region. A regional outage would need a disaster recovery plan, such as a cross-Region replica.

## Repository

```text
infrastructure/   six CloudFormation stacks, deployed in order
app/              Flask application, static files and tests
scripts/          deploy, destroy, load test, failover test
docs/             architecture diagram and screenshot
.github/          CI: template lint, shell lint, application tests
```
