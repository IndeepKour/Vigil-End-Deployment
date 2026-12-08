# Vigil Deployment Guide

This guide covers the Docker, AWS and CI/CD setup used to deploy Vigil.

The deployment uses one Next.js application container. Nginx handles incoming HTTP traffic, while Prometheus and Grafana are used for monitoring. Ansible configures the EC2 server, and GitLab CI/CD handles application builds and deployments.

## Deployment layout

```text
Developer
   |
   v
Git repository
   |
   v
GitLab CI/CD
   |
   +--> Build and checks
   |
   +--> Docker image
   |
   v
GitLab Container Registry
   |
   v
AWS EC2
   |
   +--> Nginx
   |
   +--> Vigil application
   |
   +--> Prometheus
   |
   +--> Grafana
   |
   +--> Node Exporter
   |
   +--> cAdvisor
   |
   +--> Blackbox Exporter

Additional services:
- Supabase Postgres for audit events
- CloudWatch for server logs and metrics
- S3 for backups
```

## Files used for deployment

| File or directory | Purpose |
|---|---|
| `Dockerfile` | Builds the Next.js application image |
| `docker-compose.yml` | Runs the application and monitoring services |
| `.gitlab-ci.yml` | Defines the CI/CD pipeline |
| `nginx/vigil.conf` | Nginx reverse proxy configuration |
| `ansible/site.yml` | Configures the EC2 server |
| `ansible/files/cloudwatch-agent.json` | CloudWatch agent configuration |
| `monitoring/` | Prometheus, Grafana and exporter configuration |
| `scripts/backup.sh` | Sends monitoring backups to S3 |
| `helm/vigil/` | Kubernetes Helm chart |

## 1. Run the stack locally

Install Docker and the Docker Compose plugin.

Create the environment file:

```bash
cp .env.example .env
```

Add a Grafana admin password to `.env`:

```env
GRAFANA_ADMIN_PASSWORD=your-strong-password
```

Add the application environment values required by the Compose configuration.

Start the stack:

```bash
docker compose up -d --build
```

Check the containers:

```bash
docker compose ps
```

Useful local endpoints:

| Service | Address |
|---|---|
| Vigil | `http://localhost:3000` |
| Grafana | `http://localhost:3001/grafana/` |
| Prometheus | `http://localhost:9090` |

To view logs:

```bash
docker compose logs -f
```

Stop the stack:

```bash
docker compose down
```

The named Docker volumes keep Prometheus and Grafana data between container restarts. Do not use `docker compose down -v` unless you intend to remove those volumes.

## 2. Prepare AWS

The deployment uses an Ubuntu EC2 instance.

### S3 bucket

Create an S3 bucket for backups. Keep Block Public Access enabled.

The backup script uses the `S3_BUCKET` environment variable to determine where files should be uploaded.

### EC2 IAM role

Attach an IAM role to the EC2 instance.

The role needs:

- `CloudWatchAgentServerPolicy`
- Permission to upload backup objects to the selected S3 bucket
- Permission to list the bucket if required by the backup workflow

A limited S3 policy can look like this:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "s3:PutObject"
      ],
      "Resource": "arn:aws:s3:::BUCKET_NAME/*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "s3:ListBucket"
      ],
      "Resource": "arn:aws:s3:::BUCKET_NAME"
    }
  ]
}
```

Replace `BUCKET_NAME` with the actual bucket name.

### Security group

Configure inbound access for the services you need.

| Port | Purpose |
|---|---|
| 22 | SSH administration and CI/CD deployment |
| 80 | HTTP traffic through Nginx |

Restrict SSH access to trusted sources wherever possible. Do not expose Prometheus or other internal monitoring ports directly to the public internet. Use an SSH tunnel or an appropriately secured access method.

### Launch the instance

Launch an Ubuntu EC2 instance and attach:

- The security group
- The IAM instance profile
- Your SSH key pair
- Suitable storage for the application and monitoring data

Record the public IP address or DNS name.

## 3. Configure EC2 with Ansible

Install Ansible on the machine from which you will run the playbook.

For an Ubuntu server, connect over SSH:

```bash
ssh -i vigil-key.pem ubuntu@EC2_PUBLIC_IP
```

The repository contains the Ansible playbook and inventory files under `ansible/`.

To configure the EC2 instance, update `ansible/inventory.remote.ini` with the server's address and SSH key path.

Then run:

```bash
cd ansible

ansible-playbook \
  -i inventory.remote.ini \
  site.yml \
  -e s3_bucket=BUCKET_NAME
```

Replace `BUCKET_NAME` with your S3 bucket.

The playbook handles the server setup, including Docker, the Compose plugin, Nginx, AWS CLI and the CloudWatch agent. It also configures the application directory, monitoring files and scheduled backup task.

Review `ansible/site.yml` before running it on a new server. The playbook is the source of truth for the exact tasks being applied.

After changing the Ansible, Nginx, Compose or monitoring configuration, run the playbook again to apply the changes.

## 4. Configure GitLab CI/CD

The pipeline is defined in:

```text
.gitlab-ci.yml
```

It contains the following stages:

1. **Build** — installs dependencies and builds the Next.js application.
2. **Test** — runs linting and TypeScript checks.
3. **Docker Build** — creates the application image.
4. **Push** — sends the image to the GitLab Container Registry.
5. **Deploy** — connects to EC2, updates the environment file, pulls the image and restarts the Compose stack.

### GitLab project

Create a GitLab project and push the repository to it.

For example:

```bash
git remote add gitlab https://gitlab.com/USERNAME/vigil.git
git push -u gitlab main
```

Use your actual GitLab namespace and repository name.

### Registry access

Create a GitLab deploy token with permission to read the container registry.

The pipeline also uses GitLab's predefined registry variables for image publishing.

Keep registry credentials in GitLab CI/CD variables. Do not add them to the repository.

### CI/CD variables

Add the following variables under:

```text
Settings -> CI/CD -> Variables
```

| Variable | Type | Purpose |
|---|---|---|
| `NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY` | Variable | Clerk publishable key used during the build |
| `NEXT_PUBLIC_SITE_URL` | Variable | Public application URL |
| `EC2_HOST` | Variable | EC2 public IP or hostname |
| `EC2_USER` | Variable | SSH username, usually `ubuntu` |
| `SSH_PRIVATE_KEY` | File | Private SSH key used by the deployment job |
| `PROD_ENV` | File | Runtime environment file for the application |

The `PROD_ENV` file should contain the environment variables required by the application and Compose stack.

Example structure:

```env
NEXT_PUBLIC_SITE_URL=http://EC2_PUBLIC_IP
NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY=pk_test_REPLACE_ME
CLERK_SECRET_KEY=sk_test_REPLACE_ME

NEXT_PUBLIC_CLERK_SIGN_IN_URL=/sign-in
NEXT_PUBLIC_CLERK_SIGN_UP_URL=/sign-up
NEXT_PUBLIC_CLERK_SIGN_IN_FALLBACK_REDIRECT_URL=/dashboard
NEXT_PUBLIC_CLERK_SIGN_UP_FALLBACK_REDIRECT_URL=/dashboard/security

SUPABASE_URL=https://PROJECT_REF.supabase.co
SUPABASE_SERVICE_ROLE_KEY=REPLACE_ME
CLERK_WEBHOOK_SIGNING_SECRET=REPLACE_ME

GRAFANA_ADMIN_PASSWORD=REPLACE_WITH_A_STRONG_PASSWORD
```

These are example values only. Use your own credentials in the GitLab file variable.

Mark sensitive variables as masked and protected where the pipeline configuration allows it. The SSH private key and production environment file must never be committed to Git.

### Deployment

When a pipeline runs on `main`, it builds and pushes the image before starting the deployment job.

The deployment job:

- Connects to EC2 using SSH.
- Transfers the production environment file.
- Updates the image reference.
- Pulls the latest image.
- Restarts the Compose services.
- Checks the application endpoint.

Check the GitLab job logs if a stage fails. Do not print environment file contents or private key values while troubleshooting.

## 5. Verify the deployment

After deployment, check the following.

### Application

Open:

```text
http://EC2_PUBLIC_IP/
```

### Containers

Connect to EC2 and run:

```bash
docker compose -f /opt/vigil/docker-compose.yml ps
```

Check application logs:

```bash
docker compose -f /opt/vigil/docker-compose.yml logs -f app
```

### Grafana

Open:

```text
http://EC2_PUBLIC_IP/grafana/
```

Sign in using the configured Grafana admin credentials.

The Vigil Overview dashboard is provisioned from the files under:

```text
monitoring/grafana/
```

### Prometheus

Prometheus is bound to localhost on the server. Create an SSH tunnel:

```bash
ssh -i vigil-key.pem \
  -L 9090:127.0.0.1:9090 \
  ubuntu@EC2_PUBLIC_IP
```

Then open:

```text
http://localhost:9090
```

Check **Status -> Targets** and confirm the configured targets are healthy.

### CloudWatch

Check the CloudWatch log group:

```text
/vigil/nginx
```

The CloudWatch agent configuration is stored in:

```text
ansible/files/cloudwatch-agent.json
```

### S3 backup

The backup script is:

```text
scripts/backup.sh
```

On the EC2 instance, run:

```bash
sudo S3_BUCKET=BUCKET_NAME /opt/vigil/backup.sh
```

Then check the S3 bucket for the uploaded backup files.

The EC2 instance needs the correct IAM permissions and AWS CLI configuration for this command to work.

## 6. Monitoring and alerts

The monitoring configuration is stored under `monitoring/`.

It includes:

- Prometheus for metrics collection.
- Grafana for dashboards.
- Node Exporter for host metrics.
- cAdvisor for container metrics.
- Blackbox Exporter for endpoint checks.

The Prometheus alert configuration includes checks for:

- Targets becoming unavailable.
- The application becoming unavailable.
- The application container disappearing.
- High CPU usage.
- High memory usage.
- High disk usage.

The exact scrape targets and thresholds are defined in the monitoring configuration files.

## 7. Kubernetes deployment with Helm

The repository also includes a Helm chart under:

```text
helm/vigil/
```

It defines the Kubernetes Deployment, Service, Ingress, ConfigMap and Secret resources.

The chart is intended for a cluster with an Nginx ingress controller and access to the application image in the GitLab Container Registry.

Create a separate values file for your environment. Do not commit real credentials.

Example:

```yaml
image:
  repository: registry.gitlab.com/USERNAME/vigil
  tag: latest

ingress:
  enabled: true
  host: vigil.local

config:
  NEXT_PUBLIC_SITE_URL: http://vigil.local

secrets:
  NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY: REPLACE_ME
  CLERK_SECRET_KEY: REPLACE_ME
  SUPABASE_URL: REPLACE_ME
  SUPABASE_SERVICE_ROLE_KEY: REPLACE_ME
  CLERK_WEBHOOK_SIGNING_SECRET: REPLACE_ME
```

Create a registry pull secret:

```bash
kubectl create secret docker-registry gitlab-registry \
  --docker-server=registry.gitlab.com \
  --docker-username=DEPLOY_TOKEN_USERNAME \
  --docker-password=DEPLOY_TOKEN_PASSWORD
```

Install or update Vigil:

```bash
helm upgrade --install vigil helm/vigil \
  -f values-secrets.yaml \
  --set 'imagePullSecrets[0].name=gitlab-registry'
```

Check the resources:

```bash
kubectl get pods,services,ingress
```

The chart's replica count, resource requests, limits and health probes are configured in `helm/vigil/values.yaml`.

## Troubleshooting

| Problem | What to check |
|---|---|
| Build fails because of Clerk configuration | Check `NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY` in GitLab variables |
| Deployment cannot connect to EC2 | Check `EC2_HOST`, `EC2_USER`, `SSH_PRIVATE_KEY` and security group rules |
| Docker cannot pull the image | Check registry credentials and image permissions |
| Compose reports a missing Grafana password | Check `GRAFANA_ADMIN_PASSWORD` in the production environment file |
| Grafana has no metrics | Check Prometheus targets and exporter containers |
| Prometheus target is down | Check the target address, container status and network configuration |
| S3 backup fails | Check `S3_BUCKET`, the EC2 IAM role and AWS CLI access |
| Clerk webhook does not work | Check the public endpoint, signing secret and webhook event configuration |

