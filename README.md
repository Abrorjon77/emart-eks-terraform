# emart-eks-terraform

Terraform configuration to provision an AWS EKS cluster for the emart application.

---

## Prerequisites

Make sure you have these installed and configured before starting:

| Tool | Version | Install |
|---|---|---|
| Terraform | >= 1.10.0 | https://developer.hashicorp.com/terraform/downloads |
| AWS CLI | v2 | https://docs.aws.amazon.com/cli/latest/userguide/install-cliv2.html |
| kubectl | any recent | https://kubernetes.io/docs/tasks/tools/ |

Configure your AWS credentials:

```bash
aws configure
# Enter: Access Key ID, Secret Access Key, region (us-east-1), output format (json)
```

---

## Quick start (fresh AWS account, no bucket yet)

Run these in order. Each step depends on the one before it.

```bash
# 1. Create the state bucket, DNS zone, certificate and secrets (bootstrap keeps its own state locally)
cd bootstrap
cat > terraform.tfvars <<'EOF'      # gitignored; secrets never go into a .tf file
mysql_password         = "<your-mysql-password>"
grafana_admin_password = "<a-long-random-password>"
slack_webhook_url      = "https://hooks.slack.com/services/..."   # Slack Incoming Webhook for alerts
EOF
terraform init
terraform plan          # 14 to add: bucket + 3 settings, hosted zone, certificate, 2 validation records, 3 secrets + their values
terraform apply         # type "yes"
terraform output name_servers   # paste these 4 into GoDaddy, see "Step 1b"
cd ..

# 2. Point the main config at the bucket
cat > backend.tf <<'EOF'
terraform {
  backend "s3" {
    bucket       = "vprofile-terraform-state-1"
    key          = "emart-eks/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
  }
}
EOF

# 3. Create the EKS cluster (its state goes into the S3 bucket)
terraform init
terraform plan
terraform apply
```

The steps below explain each part in more detail.

---

## Step 1 — Create the S3 state bucket with `bootstrap/`

The main config stores its state in S3, so the bucket must exist first. The [bootstrap/](bootstrap/) folder is a small, separate Terraform config that creates it (versioned, encrypted, public access blocked). It also creates everything that must survive cluster rebuilds: the Route 53 hosted zone, the ACM certificate (Step 1b), and the secrets in AWS Secrets Manager (see [Secrets](#secrets)).

**Why this works:** `bootstrap/` has no `backend` block, so its state is saved as a local file (`bootstrap/terraform.tfstate`) and does not need S3. That is what lets it create the bucket the main config depends on.

First create `bootstrap/terraform.tfvars` (gitignored) with the three secret values. They have no defaults, so `terraform apply` asks for them if the file is missing:

```hcl
mysql_password         = "<your-mysql-password>"
grafana_admin_password = "<a-long-random-password>"
slack_webhook_url      = "https://hooks.slack.com/services/..."
```

For the Slack URL: create a channel (for example `#emart-alerts`), then at api.slack.com/apps → **Create App → Incoming Webhooks → On → Add New Webhook** and pick that channel.

Then run it once:

```bash
cd bootstrap
terraform init
terraform apply                                   # uses the default bucket name
# or: terraform apply -var="bucket_name=<your-unique-bucket-name>"
cd ..
```

S3 bucket names are globally unique. If the default `vprofile-terraform-state-1` is taken, pass your own name as shown above, and use that same name in `backend.tf` (Step 2).

| Error | Cause | Fix |
|---|---|---|
| `NoSuchBucket` on root `terraform init` | The main config was initialised before the bucket existed | Run `bootstrap/` first |
| `BucketAlreadyExists` | Another AWS account owns that name | Pick a different `bucket_name` |
| `BucketAlreadyOwnedByYou` | The bucket exists but is not in bootstrap's state (created with the CLI, or `bootstrap/terraform.tfstate` was lost) | Import it, see below |

**Bucket already exists?** If it was created earlier with the AWS CLI, import it instead of creating it:

```bash
cd bootstrap
terraform init
for r in aws_s3_bucket aws_s3_bucket_versioning aws_s3_bucket_server_side_encryption_configuration aws_s3_bucket_public_access_block; do
  terraform import "$r.state" vprofile-terraform-state-1
done
terraform apply   # only fills in any missing settings or tags
cd ..
```

The bucket has `prevent_destroy` set, so `terraform destroy` in `bootstrap/` will refuse to delete it. Keep `bootstrap/terraform.tfstate` safe; it is gitignored.

---

## Step 1b — Point the GoDaddy domain at Route 53 (once)

`bootstrap/` also creates the Route 53 hosted zone for `registan.xyz` (change `domain_name` in `bootstrap/variables.tf` and `variables.tf` for another domain) and a free ACM certificate for `registan.xyz` and `*.registan.xyz`. Both are kept between cluster rebuilds, so the nameservers never change.

1. Get the zone's nameservers:
   ```bash
   cd bootstrap && terraform output name_servers && cd ..
   ```
2. In GoDaddy: **My Products → registan.xyz → DNS → Nameservers → Change nameservers → I'll use my own nameservers**. Enter the 4 values (without the trailing dot) and save.
3. Wait for the change to spread (minutes to a few hours), then check:
   ```bash
   dig +short NS registan.xyz          # should list the same 4 nameservers
   aws acm list-certificates --region us-east-1 \
     --query "CertificateSummaryList[?DomainName=='registan.xyz'].Status"   # should become ISSUED
   ```

The domain stays registered at GoDaddy; only its DNS is served by Route 53 ($0.50/month). Deploy the app only after the certificate is `ISSUED`, because the ALB's HTTPS listener needs it.

---

## Step 2 — Create `backend.tf`

This file is gitignored — you must create it manually. Create `backend.tf` in the root of the repo, using the bucket name from Step 1:

```hcl
terraform {
  backend "s3" {
    bucket       = "vprofile-terraform-state-1"
    key          = "emart-eks/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true   # state locking in S3, no DynamoDB table needed
  }
}
```

---

## Step 3 — (Optional) Override default variables

Default values are already set and will work out of the box:

| Variable | Default | Description |
|---|---|---|
| `region` | `us-east-1` | AWS region |
| `cluster_name` | `emart-eks-cluster` | EKS cluster name |
| `kubernetes_version` | `1.36` | EKS Kubernetes version |
| `instance_types` | `["t3.large", "t3a.large", "m5.large", "m5a.large"]` | Worker node instance types |
| `capacity_type` | `ON_DEMAND` | `SPOT` (cheaper, can be interrupted) or `ON_DEMAND` |
| `desired_nodes` | `2` | Number of nodes to run (1 is not enough memory for the monitoring stack) |
| `min_nodes` | `1` | Minimum nodes |
| `max_nodes` | `2` | Maximum nodes |

To override, create a `terraform.tfvars` file (also gitignored):

```hcl
cluster_name  = "my-cluster"
capacity_type = "SPOT"
```

Or pass values inline at apply time:

```bash
terraform apply -var="capacity_type=SPOT"
```

**Spot or On-Demand?** Spot is about 60% cheaper, but AWS can take the nodes back, and sometimes has none to give: on 2026-11-09 Spot capacity ran out in one AZ and the whole site went down for ~10 minutes. That is why the default is On-Demand. Changing `capacity_type` replaces the node group (all nodes are recreated), so change it while the cluster is stopped.

---

## Step 4 — Initialise Terraform

Downloads providers and connects to the S3 backend:

```bash
terraform init
```

---

## Step 5 — Preview the changes

Shows everything that will be created before touching AWS:

```bash
terraform plan
```

---

## Step 6 — Create the cluster

```bash
terraform apply
```

Type `yes` when prompted. Takes **10–15 minutes** to complete.

When done, Terraform prints:

```
cluster_name     = "emart-eks-cluster"
cluster_endpoint = "https://xxxx.gr7.us-east-1.eks.amazonaws.com"
cluster_arn      = "arn:aws:eks:us-east-1:..."
```

---

## Step 7 — Connect kubectl to the cluster

```bash
aws eks update-kubeconfig --region us-east-1 --name emart-eks-cluster   # use your cluster_name if you overrode it
```

Verify the nodes are ready, and which AZ each one is in:

```bash
kubectl get nodes -L topology.kubernetes.io/zone
```

Expected output (2 nodes, usually one per AZ; EKS does not guarantee the split):

```
NAME                           STATUS   ROLES    AGE   VERSION    ZONE
ip-10-0-10-x.ec2.internal      Ready    <none>   2m    v1.36.x    us-east-1b
ip-10-0-11-x.ec2.internal      Ready    <none>   2m    v1.36.x    us-east-1a
```

---

## What gets created

- VPC (`10.0.0.0/16`) with 2 public subnets (`10.0.0.0/24`, `10.0.1.0/24`) and 2 private subnets (`10.0.10.0/24`, `10.0.11.0/24`), one of each in 2 AZs. Load balancers use the public subnets; worker nodes run only in the private ones. A load balancer can only reach nodes in AZs where it has a subnet, so each private subnet has a public subnet in its AZ.
- One NAT gateway in the first public subnet, shared by both private subnets, so worker nodes can reach the internet
- Internet Gateway and route tables
- EKS control plane (Kubernetes 1.36)
- Managed node group — 2× On-Demand worker nodes (t3.large class) spread across both private subnets (2 so the monitoring stack fits)
- IAM roles for the cluster and nodes
- OIDC provider (enables pods to assume IAM roles)
- EBS CSI Driver addon (enables Kubernetes persistent volumes on EBS)
- AWS Load Balancer Controller (Helm chart in `kube-system`, IAM role via IRSA). It turns Kubernetes `Ingress` resources into ALBs. The IAM policy is the official one, kept in [policies/aws-load-balancer-controller.json](policies/aws-load-balancer-controller.json); when you bump `alb_controller_chart_version`, update the policy from the same release.
- ExternalDNS (Helm chart in `kube-system`, IAM role via IRSA, limited to the `registan.xyz` zone). It reads the hostnames on the Ingress and keeps the Route 53 records pointing at the current ALB, so a rebuild needs no DNS changes. With `policy=sync` it also deletes those records when the app is deleted.
- External Secrets Operator (Helm chart in `external-secrets`, IAM role via IRSA that can only read secrets named `emart/*`). The Helm charts in `emart-k8s-config` ask it for the secrets below, so there is no `kubectl create secret` step.

### Secrets

All three are created by `bootstrap/` in AWS Secrets Manager and kept between rebuilds ($0.40/month each):

| Secret | Contents | Copied into the cluster as | Used by |
|---|---|---|---|
| `emart/mysql` | `password` | `mysql-secret` (namespace `emart`) | MySQL and `javaapi` |
| `emart/grafana` | `username`, `password` | `grafana-admin` (namespace `monitoring`) | Grafana login |
| `emart/alertmanager` | `slack_webhook_url` | `alertmanager-slack` (namespace `monitoring`) | Alertmanager, to post alerts to Slack |

- **Where you set them:** `bootstrap/terraform.tfvars` (gitignored). The variables are `sensitive` and `ephemeral`, and the secrets use write-only arguments, so the values are never written to `.tf` files, plan files or `terraform.tfstate`.
- **Use the MySQL password the app expects.** The `javaapi` image connects with it, so a different value breaks the app.
- **To change one:** edit `terraform.tfvars`, bump that secret's `secret_string_wo_version` in [bootstrap/secrets.tf](bootstrap/secrets.tf) (Terraform cannot see a write-only value change otherwise), run `terraform apply` in `bootstrap/`. External Secrets updates the Kubernetes secret within an hour (`refreshInterval`). MySQL itself only reads its password on first start, so changing the password of an existing database also needs an `ALTER USER` inside MySQL.
- **To read one:** `aws secretsmanager get-secret-value --secret-id emart/mysql --query SecretString --output text`

---

## Destroy the cluster

The ALB is created by the controller, not by Terraform, so delete the app first. Otherwise the ALB is left behind, keeps billing, and blocks deleting the VPC:

```bash
# 1. Delete the app and the monitoring stack; the Argo CD finalizer also deletes their
#    Ingresses, so the controller removes the shared ALB (it stays while either Ingress exists)
kubectl delete -f ~/emart-k8s-config/argocd/application.yaml
kubectl delete -f ~/emart-k8s-config/argocd/monitoring/

# 2. Wait until no ALB is left
aws elbv2 describe-load-balancers --region us-east-1 --query 'LoadBalancers[].LoadBalancerName'

# 3. Tear down everything else
terraform destroy
```

> The EKS control plane costs **$0.10/hr** even when idle. Destroy when not in use.

This does not delete the S3 state bucket, which belongs to `bootstrap/` and has `prevent_destroy` set. The bucket costs only a few cents a month.

---

## Estimated cost

| Resource | Rate |
|---|---|
| EKS control plane | $0.10 / hr |
| 2 t3.large-class nodes | ~$0.166 / hr On-Demand (~$0.06–0.095 / hr with Spot) |
| NAT gateway (one, shared by both private subnets) | $0.045 / hr + $0.045 / GB processed |
| Route 53 hosted zone (kept between rebuilds) | $0.50 / month |
| Secrets Manager: `emart/mysql`, `emart/grafana`, `emart/alertmanager` (kept between rebuilds) | $1.20 / month |
| ALB (created when the app is deployed) | ~$0.0225 / hr + LCU usage, plus ~$0.01 / hr for its 2 public IPs |
| **Total** | **~$0.34 / hr (~$250 / month if left running 24/7) with On-Demand nodes and the app deployed** |

The second private subnet costs nothing. Destroying the cluster when not in use is what keeps the bill low.

---

## Related repositories

| Repo | Purpose |
|---|---|
| `emart-eks-terraform` | This repo — AWS infrastructure |
| `emart-k8s-config` | App Helm chart and Argo CD Applications, including monitoring: Prometheus, Grafana, Loki, Alloy, Alertmanager (Slack) and the blackbox probe for the SLO |
| `emartapp` | Application source code and GitHub Actions CI/CD |
