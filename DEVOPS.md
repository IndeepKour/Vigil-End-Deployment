# Vigil DevOps Guide

Full flow: laptop (Docker Compose) -> GitHub and GitLab -> GitLab CI/CD -> GitLab Container Registry -> AWS EC2 (Ansible, Docker, Nginx) -> Prometheus, Grafana, CloudWatch, S3. A Helm chart is included for the Kubernetes step.

## How the project maps to the system flow

| System flow | In this repository |
|---|---|
| Frontend and backend containers | One Next.js container (`app`). Pages and API routes ship together. |
| Database | Supabase hosted Postgres (external). Schema in `supabase/schema.sql`. |
| Docker network and volumes | `vigil_net` network, `prometheus_data` and `grafana_data` volumes |
| GitLab pipeline | `.gitlab-ci.yml` with Build, Test, Docker Build, Push, Deploy |
| Ansible | `ansible/site.yml` |
| Nginx reverse proxy | `nginx/vigil.conf`, installed on the host by Ansible |
| Monitoring | `monitoring/`, Prometheus, Grafana, node-exporter, cAdvisor, blackbox |
| S3 | `scripts/backup.sh`, daily cron created by Ansible |
| CloudWatch | CloudWatch agent configured by Ansible (`ansible/files/cloudwatch-agent.json`) |
| Kubernetes and Helm | `helm/vigil` |

## Repository layout

```
Dockerfile
docker-compose.yml
.gitlab-ci.yml
nginx/vigil.conf
monitoring/
  prometheus/prometheus.yml
  prometheus/alerts.yml
  blackbox/blackbox.yml
  grafana/provisioning/
  grafana/dashboards/vigil-overview.json
ansible/
  site.yml
  ansible.cfg
  inventory.local.ini
  inventory.remote.ini
  files/cloudwatch-agent.json
scripts/backup.sh
helm/vigil/
```

## 1. Run locally with Docker Compose

```
cp .env.example .env
```

Add `GRAFANA_ADMIN_PASSWORD=<password>` to `.env`, then:

```
docker compose up -d --build
```

App on `http://localhost:3000`, Grafana on `http://localhost:3001/grafana/`, Prometheus on `http://localhost:9090`.

## 2. AWS resources

1. S3: create a bucket, for example `vigil-backups-<name>-<random>`. Keep Block Public Access on.
2. IAM role for EC2 (`vigil-ec2-role`): attach the managed policy `CloudWatchAgentServerPolicy`, plus this inline policy:

```
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:ListBucket"],
      "Resource": [
        "arn:aws:s3:::BUCKET_NAME",
        "arn:aws:s3:::BUCKET_NAME/*"
      ]
    }
  ]
}
```

3. Security group `vigil-sg`: inbound 22 (SSH) and 80 (HTTP) only. GitLab shared runners use changing IP addresses, so port 22 must accept connections from anywhere for CI deploys. Access is key-only.
4. Launch EC2: Ubuntu Server (22.04 or 24.04), `t3.small`, 20 GB gp3, new key pair `vigil-key`, security group `vigil-sg`, Advanced details -> IAM instance profile `vigil-ec2-role`.
5. Note the public IPv4 address.

## 3. Configure the server with Ansible

```
ssh -i vigil-key.pem ubuntu@EC2_PUBLIC_IP
sudo apt update && sudo apt install -y ansible git
git clone https://github.com/IndeepKour/Vigil.git
cd Vigil/ansible
ansible-playbook site.yml -e s3_bucket=BUCKET_NAME
```

The playbook installs Docker and the compose plugin, Nginx, AWS CLI, the CloudWatch agent, creates a 2 GB swap file, copies the compose and monitoring files to `/opt/vigil`, installs the Nginx proxy config, and schedules the daily S3 backup.

To run it from your own machine instead, edit `ansible/inventory.remote.ini` and run `ansible-playbook -i inventory.remote.ini site.yml -e s3_bucket=BUCKET_NAME`. Ansible needs Linux, macOS or WSL.

Re-run the playbook any time `monitoring/`, `nginx/` or `docker-compose.yml` changes.

## 4. GitLab

1. Create a blank project named `vigil` on GitLab (no README).
2. Push the same code to both remotes:

```
git remote add gitlab https://gitlab.com/<username>/vigil.git
git push gitlab main
```

3. Settings -> Repository -> Deploy tokens: name `gitlab-deploy-token`, scope `read_registry`.
4. Settings -> CI/CD -> Variables:

| Key | Type | Value |
|---|---|---|
| `NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY` | Variable | Clerk publishable key |
| `NEXT_PUBLIC_SITE_URL` | Variable | `http://EC2_PUBLIC_IP` |
| `EC2_HOST` | Variable | EC2 public IP |
| `EC2_USER` | Variable | `ubuntu` |
| `SSH_PRIVATE_KEY` | File | contents of `vigil-key.pem`, ending with a newline |
| `PROD_ENV` | File | runtime environment, below |

`PROD_ENV` contents:

```
NEXT_PUBLIC_SITE_URL=http://EC2_PUBLIC_IP
NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY=pk_test_...
CLERK_SECRET_KEY=sk_test_...
NEXT_PUBLIC_CLERK_SIGN_IN_URL=/sign-in
NEXT_PUBLIC_CLERK_SIGN_UP_URL=/sign-up
NEXT_PUBLIC_CLERK_SIGN_IN_FALLBACK_REDIRECT_URL=/dashboard
NEXT_PUBLIC_CLERK_SIGN_UP_FALLBACK_REDIRECT_URL=/dashboard/security
SUPABASE_URL=https://<ref>.supabase.co
SUPABASE_SERVICE_ROLE_KEY=...
CLERK_WEBHOOK_SIGNING_SECRET=whsec_...
GRAFANA_ADMIN_PASSWORD=<strong password>
```

5. Pipeline runs on every push to `main`: Build -> Test (lint and type check) -> Docker Build -> Push -> Deploy. Deploy copies `.env` to the server, pulls the new image, restarts the stack and checks that `http://EC2_PUBLIC_IP/` answers.

GitLab.com may ask for identity verification before shared runners can be used on a new account.

## 5. Verify

| Check | How |
|---|---|
| App | `http://EC2_PUBLIC_IP/` |
| Grafana | `http://EC2_PUBLIC_IP/grafana/`, user `admin`, dashboard "Vigil Overview" |
| Prometheus | `ssh -i vigil-key.pem -L 9090:127.0.0.1:9090 ubuntu@EC2_PUBLIC_IP`, then `http://localhost:9090`, Status -> Targets and Alerts |
| Containers | `docker ps` on the server |
| CloudWatch | Log group `/vigil/nginx`, metrics namespace `CWAgent` |
| S3 backup | `sudo S3_BUCKET=BUCKET_NAME /opt/vigil/backup.sh`, then check the bucket |

For a fuller server dashboard in Grafana: Dashboards -> New -> Import -> ID `1860`.

Alert rules (`monitoring/prometheus/alerts.yml`): target down, app down, app container missing, CPU above 80%, memory above 85%, disk above 85%.

## 6. Kubernetes with Helm

Run on a local cluster (minikube, kind or Docker Desktop) with an Nginx ingress controller.

Create `values-secrets.yaml` (do not commit it):

```
image:
  repository: registry.gitlab.com/<username>/vigil
  tag: latest
ingress:
  host: vigil.local
config:
  NEXT_PUBLIC_SITE_URL: http://vigil.local
secrets:
  NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY: pk_test_...
  CLERK_SECRET_KEY: sk_test_...
  SUPABASE_URL: https://<ref>.supabase.co
  SUPABASE_SERVICE_ROLE_KEY: ...
  CLERK_WEBHOOK_SIGNING_SECRET: whsec_...
```

```
kubectl create secret docker-registry gitlab-registry \
  --docker-server=registry.gitlab.com \
  --docker-username=<deploy-token-user> \
  --docker-password=<deploy-token-password>
helm upgrade --install vigil helm/vigil -f values-secrets.yaml \
  --set 'imagePullSecrets[0].name=gitlab-registry'
kubectl get pods,svc,ingress
```

The chart creates a Deployment (2 replicas, readiness and liveness probes), a Service, an Ingress, a ConfigMap and a Secret.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Pipeline `build` fails on the Clerk key | Check `NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY` is set in GitLab variables |
| Deploy cannot SSH | `SSH_PRIVATE_KEY` must be a File variable ending with a newline, port 22 open in the security group |
| `docker compose` asks for `GRAFANA_ADMIN_PASSWORD` | Missing from `PROD_ENV` |
| Grafana shows no data | Check Targets in Prometheus, all should be `UP` |
| Clerk webhook | Needs a public HTTPS domain. Put a domain in front of the instance and run certbot for Nginx |
