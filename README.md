# expense-infra-eks-v1.2

The Expense app on EKS: the cluster (Terraform) **and** everything that runs on it (declarative deploy), in one repo.

| Repo | Role after v1.2 |
| --- | --- |
| `aiops-v2/expense-infra-eks-v1` | **Reference only.** Code and manual docs kept as they are. After the state hand-over it manages nothing: never run `terraform apply/destroy` in it again |
| `aiops-v2/expense-infra-eks-v1.2` (this repo) | Owns the running cluster (Terraform) **and** everything inside it (declarative deploy) |

## Two parts

| Folder | What it is |
| --- | --- |
| `terraform/` | **The stage.** VPC, EKS, ALB + 4 target groups, Route 53 + ACM, AWS Load Balancer Controller, EBS CSI driver + `gp3` StorageClass, workstation `expense-ws`. Same code as `expense-infra-eks-v1` (no changes) |
| `deploy/` | **Everything on the stage.** The app as plain YAML (`deploy/app/`, `kubectl apply -f`); our monitoring objects as plain YAML + Kustomize for the dashboards (`deploy/monitoring/objects/`); kube-prometheus-stack and the blackbox exporter with Helm and values files. `deploy.sh app \| monitoring \| all`. **Your domain and alert e-mails: `deploy/settings.env`** |
| `monitoring/` | Rule unit tests, the k6 script and its generator, pinned versions |

## Phases

| Phase | Where | Command |
| --- | --- | --- |
| 1 | laptop | `terraform apply` in `terraform/` (see `terraform/README.md` for variables and outputs) |
| 2 | workstation | set `DOMAIN`, `ALERT_EMAIL_FROM`, `ALERT_EMAIL_TO` in `deploy/settings.env`, fill `deploy/secrets/`, then `deploy/deploy.sh app` (the expense app) |
| 3 | workstation | `deploy/deploy.sh monitoring` (kube-prometheus-stack, blackbox, our monitoring objects) |

```bash
# workstation
cd ~ && git clone https://github.com/aiops-v2/expense-infra-eks-v1.2.git && cd expense-infra-eks-v1.2
vi deploy/settings.env                                 # DOMAIN (= domain_name in terraform.tfvars), ALERT_EMAIL_FROM, ALERT_EMAIL_TO
cp deploy/secrets.example/*.yaml deploy/secrets/       # then edit: replace every CHANGE_ME
deploy/deploy.sh app
deploy/deploy.sh monitoring                            # or both at once: deploy/deploy.sh all
```

Everything about the deploy (the rule, what each file controls, how to change a value, how to run one step,
load tests) is in [deploy/README.md](deploy/README.md).

On a fresh install you can pick new passwords, because MySQL starts empty. `EXPORTER_PASSWORD` in `mysql-credentials` must equal the password in `.my.cnf` of `mysql-exporter-cnf`. Nothing in `deploy/secrets/` is committed (`.gitignore`).

## Cost and destroy

The cluster costs money for every hour it runs (EKS control plane, NAT, nodes, ALB, workstation; about USD 0.31/hour). At the end of each class:

```bash
# workstation: remove what deploy.sh installed, so the PVC volumes and the ALB targets go first
kubectl delete -k deploy/monitoring/objects/ --ignore-not-found
kubectl delete -f deploy/app/ --ignore-not-found
helm uninstall blackbox kps -n monitoring
kubectl delete pvc --all -n expense ; kubectl delete pvc --all -n monitoring
kubectl delete namespace expense monitoring

# laptop
cd terraform && terraform destroy
```

Next class: `terraform apply` + `deploy/deploy.sh all`, **from this repo only**.

## Terraform state: hand the running cluster over (once)

The old repo `expense-infra-eks-v1/terraform/` has **no `backend` block**, so its state is **local**: `terraform.tfstate` in that folder on the laptop (Case A). This repo also has no backend block, so the state moves as a file. Nothing in AWS is recreated.

Run on the laptop (Git Bash). The paths below are where both repos sit on the course laptop. Change `C:/learning/aiops-02` if yours differ.

```bash
OLD=/c/learning/aiops-02/expense-infra-eks-v1/terraform
NEW=/c/learning/aiops-02/expense-infra-eks-v1.2/terraform

# 1. copy the state and your variables (terraform.tfvars is never committed)
cp "$OLD/terraform.tfstate" "$NEW/"
cp "$OLD/terraform.tfvars"  "$NEW/"

# 2. init + plan in the new repo
cd "$NEW" && terraform init
terraform plan        # must say: No changes. Your infrastructure matches the configuration.

# 3. only after "No changes": retire the old state so the old repo can't act
mv "$OLD/terraform.tfstate"        "$OLD/terraform.tfstate.moved-to-v1.2"
mv "$OLD/terraform.tfstate.backup" "$OLD/terraform.tfstate.backup.moved-to-v1.2" 2>/dev/null || true
```

Rules:

- If `terraform plan` shows **anything** other than `No changes`, stop. Do not apply. The diff means the copied code is not identical to what built the cluster: report it.
- Don't run `terraform apply` in the old repo while you do this, or in the time between steps 1 and 3.
- Use the same `terraform.tfvars` values as in the old repo. Copy the file locally and never commit it.
- The workstation is part of the moved state. It keeps running and nothing changes on it; just `git clone` this repo there.
- After the hand-over, add this one line at the top of the old repo's `README.md`; it is the only change to that repo:
  `> Infrastructure moved to expense-infra-eks-v1.2 on 2026-12-08. Do not run Terraform here.`
