# Multi-Region Failover Manager

Automated regional disaster recovery for a stateful application on AWS. Route 53 health checks shift traffic to a standby region within about a minute of the primary failing, and a failover Lambda promotes the cross-region PostgreSQL read replica so the standby region becomes fully writable. The interesting problem this project demonstrates: stateless failover is a DNS feature, stateful failover needs orchestration, and the two run on different clocks.

Built to deploy, demo, and destroy. Everything below is Terraform, sole cloud dependencies are AWS services.

## Cost and teardown risk, up front

Estimated cost: roughly **$0.07 per hour**, so about **$0.25 for a three hour deploy, demo, destroy session**.

| Item | Rate |
|---|---|
| 2x RDS db.t4g.micro (primary + replica) | ~$0.032/hr |
| 2x 20 GB gp3 storage | ~$0.007/hr |
| 2x Secrets Manager interface endpoints | ~$0.02/hr |
| Route 53 health check (fast interval) | ~$1.50/mo prorated |
| Route 53 hosted zone | free if deleted within 12 hours |
| Lambda, HTTP API, SNS, EventBridge, CloudWatch | pennies at demo volume |

Teardown risks to know about:

- **RDS is the slow part.** Creating primary plus replica takes 20 to 35 minutes, deleting them takes 10 to 20. Terraform handles ordering, just do not interrupt the destroy.
- **Promotion causes intentional drift.** The demo promotes the replica out of band, so `replicate_source_db` no longer matches state. `terraform destroy` still deletes the instance by identifier, and `skip_final_snapshot = true` plus `delete_automated_backups = true` mean nothing lingers. Do not run `terraform apply` after promoting, destroy and redeploy instead.
- **Hosted zone billing.** A hosted zone deleted within 12 hours of creation is not charged. Past that it is $0.50 for the month.
- **Secret deletion is immediate.** `recovery_window_in_days = 0` removes the secret and its replica at destroy time with no recovery window.

## Architecture

![Architecture](docs/architecture.png)

Two regions run an identical serverless app tier: an HTTP API in front of a Lambda that reads and writes an orders table in PostgreSQL. The data tier is an RDS PostgreSQL primary in us-east-1 with an encrypted cross-region read replica in us-west-2.

Failure detection and response:

1. A Route 53 health check probes the primary region's `/health` endpoint every 10 seconds from multiple checkers.
2. The DNS record for the app uses failover routing. When the health check fails, Route 53 starts answering with the standby region's endpoint. No automation involved, this is native DNS failover and takes about 30 to 60 seconds plus the 30 second record TTL.
3. A CloudWatch alarm on the health check status metric (these metrics only exist in us-east-1, which is why us-east-1 is the primary) emits an alarm state change to EventBridge.
4. An EventBridge rule forwards the event cross-region to the standby region's default bus. The failover Lambda, SNS topic, and their EventBridge rule all live in the standby region on purpose: the machinery that responds to a regional failure must not live in the failing region.
5. The failover Lambda checks the replica is promotable, calls `PromoteReadReplica`, and publishes what it did (or why it did nothing) to SNS. Promotion is idempotent by inspection: if the replica has no replication source it was already promoted and the function exits cleanly.

Until promotion completes, the standby region serves reads and returns an honest 409 on writes, which the demo uses to show the promotion actually changing behavior.

Design decisions worth calling out:

- **DNS failover and replica promotion are decoupled deliberately.** Traffic shifts in seconds regardless of how long promotion takes. The alternative, gating DNS on promotion, would extend the full outage by the promotion time.
- **Promotion is one-way.** The old primary is not demoted or fenced, which is fine for demonstrating failover and honest about what `PromoteReadReplica` gives you. The README section on failback below covers what production would add.
- **No NAT gateways anywhere.** The app Lambdas sit in private-subnet-only VPCs and reach Secrets Manager through an interface endpoint. The failover Lambda runs outside the VPC because it only talks to AWS control-plane APIs.
- **The hosted zone does not need a registered domain.** Failover routing is demonstrated with `aws route53 test-dns-answer`, which evaluates health checks exactly like a resolver. Delegating `failover.jordandesigns.io` from the real zone would make it publicly resolvable with no code changes.

## DevSecOps pipeline

GitHub Actions runs four blocking gates on every push and PR, no static AWS keys anywhere:

- **Bandit** SAST over the Lambda code, fails on findings
- **Checkov** over the Terraform, fails on any policy violation not explicitly skipped in `.checkov.yaml`
- **Trivy** config scan, fails on HIGH or CRITICAL misconfigurations
- **terraform fmt and validate**

A fifth job runs `terraform plan` using GitHub OIDC role assumption, and only activates when the `AWS_OIDC_ROLE_ARN` repo variable is set.

Security posture in the stack itself: TLS to PostgreSQL verified against the RDS CA bundle, storage encryption on both instances, credentials in Secrets Manager with cross-region replication (never in code or env vars), least-privilege IAM (the failover role can promote exactly one ARN), SNS topic encryption, API access logging, and security groups that only allow Lambda to RDS and Lambda to the Secrets Manager endpoint.

### Documented Checkov skips

Every skipped check is a deliberate demo-economics tradeoff or a documented false positive, listed with reasoning in `.checkov.yaml`. The themes: no Multi-AZ (cross-region DR is the availability story here, Multi-AZ would double RDS cost), AWS managed KMS keys instead of $1/month CMKs, 7 day log retention instead of 365, no DLQs or X-Ray at demo volume, an intentionally public demo API (health checkers cannot sign requests), no DNSSEC on a zone no resolver can reach, and one graph-check false positive on security group attachment across modules.

## Deploy

Prerequisites: Terraform >= 1.5, Python 3.12+, AWS credentials, an S3 bucket for state.

```bash
# 1. Package the app Lambda (installs pg8000 and fetches the RDS CA bundle)
./scripts/package.sh

# 2. Configure remote state
cd terraform
cp backend.hcl.example backend.hcl   # edit with your state bucket
terraform init -backend-config=backend.hcl

# 3. Deploy (RDS makes this a 25 to 35 minute apply)
terraform apply -var notification_email=you@example.com
```

Confirm the SNS subscription email when it arrives, then export the outputs the demo uses:

```bash
PRIMARY=$(terraform output -raw primary_api_endpoint)
SECONDARY=$(terraform output -raw secondary_api_endpoint)
ZONE=$(terraform output -raw hosted_zone_id)
APP_FQDN=$(terraform output -raw app_fqdn)
HC=$(terraform output -raw primary_health_check_id)
PRIMARY_FN=$(terraform output -raw primary_api_function_name)
```

## Validate

Steady state, before breaking anything:

```bash
# 1. Both regions healthy
curl -s $PRIMARY/health | jq
curl -s $SECONDARY/health | jq

# 2. Write to the primary (the JSON content type matters: API Gateway
#    base64-encodes bodies it does not recognize as text)
curl -s -X POST $PRIMARY/orders -H "Content-Type: application/json" \
  -d '{"item": "widget", "quantity": 3}' | jq

# 3. Read it back from the standby region (cross-region replication, usually
#    visible within a few seconds)
curl -s $SECONDARY/orders | jq

# 4. Writes to the standby are correctly rejected while it is a replica
curl -s -X POST $SECONDARY/orders -H "Content-Type: application/json" \
  -d '{"item": "nope"}' | jq   # expect 409

# 5. DNS answers with the primary while healthy
aws route53 test-dns-answer --hosted-zone-id $ZONE \
  --record-name $APP_FQDN --record-type CNAME \
  --query 'RecordData' --output text
```

## Demo the failover

```bash
# 1. Break the primary. /health starts returning 500.
aws lambda update-function-configuration --function-name $PRIMARY_FN \
  --environment "Variables={SIMULATE_FAILURE=true}" --region us-east-1
```

Then watch the failure cascade, in order:

```bash
# 2. Health check flips to Failure (about 20 to 30 seconds)
aws route53 get-health-check-status --health-check-id $HC \
  --query 'HealthCheckObservations[*].StatusReport.Status' --output text

# 3. DNS now answers with the standby region
aws route53 test-dns-answer --hosted-zone-id $ZONE \
  --record-name $APP_FQDN --record-type CNAME \
  --query 'RecordData' --output text

# 4. The alarm fires, EventBridge crosses regions, and the failover Lambda
#    promotes the replica. SNS email lands. Watch the logs:
aws logs tail /aws/lambda/failover-manager-failover --region us-west-2 --since 10m

# 5. Replica status goes modifying, then available as a standalone instance
aws rds describe-db-instances --db-instance-identifier failover-manager-replica-postgres \
  --region us-west-2 --query 'DBInstances[0].DBInstanceStatus'

# 6. The proof: the standby region now accepts writes (was a 409 in step 4
#    of validation, promotion typically completes in a few minutes)
curl -s -X POST $SECONDARY/orders -H "Content-Type: application/json" \
  -d '{"item": "written-after-failover"}' | jq
```

Failback in a real system is its own project: re-establish replication in the reverse direction, catch up, then fail back during a maintenance window, or treat the standby as the new primary and rebuild the old region as the new standby. For this demo, failback is destroy and redeploy.

## Destroy

```bash
cd terraform
terraform destroy
```

Then verify nothing is left billing:

```bash
aws rds describe-db-instances --region us-east-1 --query 'DBInstances[*].DBInstanceIdentifier'
aws rds describe-db-instances --region us-west-2 --query 'DBInstances[*].DBInstanceIdentifier'
aws rds describe-db-snapshots --region us-east-1 --query 'DBSnapshots[*].DBSnapshotIdentifier'
aws rds describe-db-snapshots --region us-west-2 --query 'DBSnapshots[*].DBSnapshotIdentifier'
aws route53 list-hosted-zones --query 'HostedZones[*].Name'
aws secretsmanager list-secrets --region us-east-1 --query 'SecretList[*].Name'
aws ec2 describe-vpc-endpoints --region us-east-1 --query 'VpcEndpoints[*].VpcEndpointId'
aws ec2 describe-vpc-endpoints --region us-west-2 --query 'VpcEndpoints[*].VpcEndpointId'
```

All eight should come back empty (aside from unrelated resources). The destroy takes 10 to 20 minutes, almost all of it RDS.

## Repository layout

```
app/api/            Order API Lambda (both regions)
app/failover/       Failover manager Lambda (standby region)
terraform/          Root module wiring two providers across five modules
  modules/network/  Minimal VPC per region: private subnets, SGs, SM endpoint
  modules/database/ RDS instance, parameterized as primary or replica
  modules/app/      Lambda + HTTP API + logging per region
  modules/dns/      Hosted zone, health check, failover records
  modules/failover/ Alarm, cross-region EventBridge, promotion Lambda, SNS
scripts/package.sh  Builds the app Lambda bundle
diagram.py          Architecture diagram source
.checkov.yaml       IaC gate policy with documented skips
```
