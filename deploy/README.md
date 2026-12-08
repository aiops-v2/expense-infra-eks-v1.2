# deploy/: everything on the cluster, as files in Git

| What | How it's deployed | Why |
| --- | --- | --- |
| The expense app (MySQL, backend, frontend, exporter sidecars, exporter-user Job, frontend target group binding) | **Plain YAML**, `kubectl apply -f deploy/app/` | You read exactly what Kubernetes gets |
| Our monitoring objects (ServiceMonitors, PrometheusRule, ScrapeConfigs, tool target group bindings, dashboards) | **Plain YAML** + **Kustomize** (`kubectl kustomize ... \| deploy/render.sh \| kubectl apply -f -`). Kustomize is used only to build the dashboard ConfigMaps from the JSON files | Alert annotations read `{{ $labels.pod }}`, exactly like on the VM: no Helm escaping |
| kube-prometheus-stack, blackbox exporter | **Helm** with values files | Third-party, hundreds of objects; everyone installs them with Helm |

The by-hand lesson (`kubectl create secret`, `envsubst`, `helm install` with command-line values, the `expense`
Helm chart) stays in the old repo `expense-infra-eks-v1`.

The v1.2 cluster starts empty, so `deploy.sh` is a fresh install. For a cluster that already has hand-made objects,
see the v1.1 declarative spec (`eks-v1.1-declarative-deploy-spec.md`), "Migration".

## Phases

| Phase | Where | Command | Installs |
| --- | --- | --- | --- |
| 1 | laptop | `terraform apply` (in `terraform/`) | VPC, EKS, ALB + 4 target groups, LB controller, EBS CSI + `gp3`, workstation |
| 2 | workstation | `deploy/deploy.sh app` | namespaces, Secrets, `deploy/app/`; waits until mysql, backend and frontend are ready and the exporter-user Job is complete |
| 3 | workstation | `deploy/deploy.sh monitoring` | kube-prometheus-stack (`kps`), blackbox exporter (`blackbox`), `deploy/monitoring/objects/`. Stops with a clear error if phase 2 is missing |

`deploy/deploy.sh all` runs phase 2, then phase 3. `deploy/deploy.sh loadtest smoke` starts one k6 Job (see Load test).
With no argument it prints the usage and exits 1.

```bash
cd ~ && git clone https://github.com/aiops-v2/expense-infra-eks-v1.2.git && cd expense-infra-eks-v1.2
vi deploy/settings.env                                 # DOMAIN, ALERT_EMAIL_FROM, ALERT_EMAIL_TO: the one place for them
cp deploy/secrets.example/*.yaml deploy/secrets/       # then edit: replace every CHANGE_ME
deploy/deploy.sh app
deploy/deploy.sh monitoring
```

Phase 3 never touches `deploy/app/`, so you can't switch the app's monitoring off by forgetting a file. The exporter
sidecars and metrics ports are always in the app YAML. Before phase 3 they are simply not scraped yet.

Running it twice changes nothing and restarts no pod. The exporter-user Job deletes itself 5 minutes after it
finishes; a later `kubectl apply -f deploy/app/` creates it again, and it runs again harmlessly (the SQL is idempotent).

## The rule

| Allowed in a deploy command | Not allowed |
| --- | --- |
| `kubectl apply -f <file or dir>`, `kubectl apply -k <dir>` | command-line values for Helm (`--set`, `--set-string`, `--set-file`) |
| `helm upgrade --install <release> <chart> -n <ns> --version <pinned> -f <file>` | `envsubst`, `sed`, heredocs that build YAML |
| `deploy/render.sh` in front of a file that uses a setting (`${DOMAIN}`, ...: the one exception, below) | `kubectl create ...`, and `kubectl label/annotate/edit/patch/exec` to change state |
| | any other `$VARIABLES` in a deploy command |

Values (image tags, target group names, ports) are written out in the YAML. Chart versions live in one file,
[versions.yaml](versions.yaml), and `deploy.sh` reads them from there.

**Your own settings are the one exception.** Every student has their own domain and e-mail addresses, so
they live in one file, [settings.env](settings.env):

| Setting | Meaning | Used in |
| --- | --- | --- |
| `DOMAIN` | same as `domain_name` in `terraform/terraform.tfvars` | `monitoring/kps-values.yaml` (Prometheus and Alertmanager `externalUrl`, Grafana `root_url`), `monitoring/objects/scrapeconfigs.yaml` (3 blackbox targets), `loadtest/k6-*.yaml` (`BASE_URL`) |
| `ALERT_EMAIL_FROM` | the Gmail account that sends critical alerts; also the SMTP login (`auth_username`). Its app password is `smtp-password` in `secrets/monitoring-alertmanager-secrets.yaml` | `monitoring/kps-values.yaml` (receiver `slack-and-email`) |
| `ALERT_EMAIL_TO` | who receives critical alerts | `monitoring/kps-values.yaml` (receiver `slack-and-email`) |

The files say `${DOMAIN}`, `${ALERT_EMAIL_FROM}`, `${ALERT_EMAIL_TO}`. [render.sh](render.sh) replaces exactly
these with the values from `settings.env` (and stops if one is not a valid domain / e-mail address); nothing
else changes. `deploy.sh` sends these files through it on their way to the cluster and prints the settings it
uses. To see what the cluster gets: `deploy/render.sh deploy/monitoring/kps-values.yaml`. Files without a setting
(all of `deploy/app/`) are applied as they are.

## Files

```text
deploy/
  deploy.sh                    app | monitoring | all | loadtest <profile>
  settings.env                 DOMAIN, ALERT_EMAIL_FROM, ALERT_EMAIL_TO: the only place for them
  render.sh                    fills the settings in from settings.env (file or stdin -> stdout)
  versions.yaml                kube-prometheus-stack 94.5.0, prometheus-blackbox-exporter 12.1.0
  namespaces.yaml              expense, monitoring
  secrets/                     the real Secrets (git-ignored), copied from secrets.example/
  secrets.example/             4 Secret YAMLs with CHANGE_ME
  app/                         phase 2: kubectl apply -f deploy/app/
    mysql.yaml                 headless Service + StatefulSet (mysql + mysqld-exporter, PVC gp3 5Gi)
    backend.yaml               Service (http 8080, metrics 9101) + Deployment (2 replicas)
    frontend.yaml              ConfigMap frontend-nginx + Service (http 80, metrics 9113) + Deployment (nginx + nginx-exporter)
    pdb.yaml                   backend, frontend: minAvailable 1
    exporter-user-job.yaml     creates the MySQL user 'exporter' (idempotent)
    targetgroupbinding.yaml    frontend -> target group expense-frontend
  monitoring/
    kps-values.yaml            phase 3: Helm values for kube-prometheus-stack (uses ${DOMAIN}, ${ALERT_EMAIL_*})
    blackbox-values.yaml       phase 3: Helm values for the blackbox exporter
    objects/                   phase 3: kubectl kustomize ... | deploy/render.sh | kubectl apply -f -
      kustomization.yaml       the files below + one generated ConfigMap per dashboard
      servicemonitors.yaml     backend, frontend, mysql (release: kps)
      rules/expense-rules.yaml PrometheusRule expense-rules: 8 groups
      scrapeconfigs.yaml       blackbox-public, blackbox-internal (release: kps; uses ${DOMAIN})
      targetgroupbindings.yaml grafana, prometheus, alertmanager
      dashboards/*.json        expense-panels, node-use, blackbox-probes, slo-eks
  loadtest/k6-<profile>.yaml   k6 Jobs (smoke, steady, spike, mixed; use ${DOMAIN}): deploy.sh loadtest <profile>
```

Every YAML file has comments that explain the object and the fields that matter.

## Change something

| To change | Edit | Then |
| --- | --- | --- |
| The app (replicas, image tag, env, resources, nginx config) | a file in `deploy/app/` | `kubectl apply -f deploy/app/` |
| The nginx config (ConfigMap `frontend-nginx`) | `deploy/app/frontend.yaml` | `kubectl apply -f deploy/app/` **and** `kubectl -n expense rollout restart deploy/frontend` (subPath mounts don't reload) |
| A rule or alert | `deploy/monitoring/objects/rules/expense-rules.yaml` | `kubectl kustomize deploy/monitoring/objects/ \| deploy/render.sh \| kubectl apply -f -` |
| A ServiceMonitor, ScrapeConfig, dashboard | the file in `deploy/monitoring/objects/` | `kubectl kustomize deploy/monitoring/objects/ \| deploy/render.sh \| kubectl apply -f -` |
| Prometheus, Alertmanager, Grafana settings (retention, routes, receivers, URLs) | `deploy/monitoring/kps-values.yaml` | the kps `helm upgrade` below |
| Blackbox modules | `deploy/monitoring/blackbox-values.yaml` | the blackbox `helm upgrade` below |
| A chart version | `deploy/versions.yaml` | `deploy/deploy.sh monitoring` |
| The domain, the alert e-mail addresses | `deploy/settings.env` (domain: also `domain_name` in `terraform.tfvars`) | `deploy/deploy.sh monitoring` |
| A password | `deploy/secrets/*.yaml` | `kubectl apply -f deploy/secrets/`, then restart the pods that read it (MySQL itself reads its passwords only on an empty volume) |

Commit every change, so Git stays the truth. Example: set `replicas: 3` in `deploy/app/backend.yaml`, then
`kubectl apply -f deploy/app/`. Prometheus shows 3 endpoints under `serviceMonitor/expense/backend/0`. Revert the same way.

**Deleting:** `kubectl apply` does not remove an object whose file (or YAML block) you deleted. Run
`kubectl delete -f <file>` first, then remove the file. Argo CD will do this automatically later ("prune").

### Run one step alone (from the repo root)

```bash
kubectl apply -f deploy/namespaces.yaml
kubectl apply -f deploy/secrets/
kubectl apply -f deploy/app/
deploy/render.sh deploy/monitoring/kps-values.yaml | helm upgrade --install kps prometheus-community/kube-prometheus-stack -n monitoring --version 94.5.0 -f - --wait --timeout 10m
helm upgrade --install blackbox prometheus-community/prometheus-blackbox-exporter -n monitoring --version 12.1.0 -f deploy/monitoring/blackbox-values.yaml --wait
kubectl kustomize deploy/monitoring/objects/ | deploy/render.sh | kubectl apply -f -
```

The versions are the ones in `versions.yaml`. `-f -` makes Helm read the values from the pipe. Don't run
`kubectl apply -k deploy/monitoring/objects/` directly: the ScrapeConfigs would get the literal text `${DOMAIN}`.
(Deleting is fine without render.sh: `kubectl delete -k` goes by name.) To preview a change: `kubectl diff -f deploy/app/`,
`kubectl kustomize deploy/monitoring/objects/ | deploy/render.sh | kubectl diff -f -`, or the same without `kubectl diff` to see the generated YAML.

## Secrets

The real Secret files never go into Git: `.gitignore` excludes everything in `deploy/secrets/` except `.gitkeep`.

| File | Secret | Namespace | Keys |
| --- | --- | --- | --- |
| `expense-mysql-credentials.yaml` | `mysql-credentials` | expense | `MYSQL_ROOT_PASSWORD`, `DB_USER`, `DB_PASSWORD`, `JWT_SECRET` (32+ chars: `openssl rand -hex 32`), `EXPORTER_PASSWORD` |
| `expense-mysql-exporter-cnf.yaml` | `mysql-exporter-cnf` | expense | `.my.cnf` (`[client]` `user=exporter` `password=...` `host=127.0.0.1` `port=3306`) |
| `monitoring-grafana-admin.yaml` | `grafana-admin` | monitoring | `admin-user`, `admin-password` |
| `monitoring-alertmanager-secrets.yaml` | `alertmanager-secrets` | monitoring | `slack-webhook-url`, `smtp-password` (Gmail app password of `ALERT_EMAIL_FROM`) |

- **The exporter password must be the same in `EXPORTER_PASSWORD` and in `password=` of `.my.cnf`.** The Job
  creates the MySQL user with the first. The sidecar logs in with the second.
- No `'` in any password. No `\` in `EXPORTER_PASSWORD`.
- The cluster is fresh, so any new passwords work. MySQL reads `MYSQL_ROOT_PASSWORD`, `DB_USER` and `DB_PASSWORD`
  only when it starts on an empty volume (PVC `data-mysql-0`). To change them later, delete the PVC: the database
  starts empty.
- Phase 2 applies all four Secrets, including the two for `monitoring`.
- Later lesson (not now): replace these files with `ExternalSecret` objects that read AWS Secrets Manager.

## Target groups: by name, not ARN

Terraform recreates the target groups after every `destroy`/`apply`, so their ARNs change. Every
TargetGroupBinding therefore uses `spec.targetGroupName` with the fixed Terraform names: `expense-frontend`,
`expense-grafana`, `expense-prometheus`, `expense-alertmanager`. These names are written out in
`app/targetgroupbinding.yaml` and `monitoring/objects/targetgroupbindings.yaml`.

AWS Load Balancer Controller: chart **3.7.0**, controller **v3.7.0** (Terraform `lb_controller_chart_version`).
Its `TargetGroupBinding` CRD (`elbv2.k8s.aws/v1beta1`) has `spec.targetGroupName`, and only `serviceRef` is
required. This was checked in the chart's `crds/crds.yaml`; on the cluster, `kubectl explain
targetgroupbinding.spec.targetGroupName` shows it.

## Load test

```bash
deploy/deploy.sh loadtest smoke                      # or steady, spike, mixed (deletes the previous run first)
kubectl -n expense logs -f job/k6-smoke
```

By hand: `deploy/render.sh deploy/loadtest/k6-smoke.yaml | kubectl apply -f -`. The Job deletes itself
10 minutes after it finishes.

Each file holds the ConfigMap `k6-script` (the script from `monitoring/loadtest/expense-load.js`) and the Job
`k6-<profile>`, with `BASE_URL=https://expense.${DOMAIN}` (filled in by render.sh). Each virtual user signs up first
(`POST /api/auth/signup`), because the API needs a session. After changing the script, run
`python3 monitoring/loadtest/gen-k6-manifests.py` and commit the 4 files.

## Rule tests

```bash
mkdir -p monitoring/tests/rendered
yq '.spec' deploy/monitoring/objects/rules/expense-rules.yaml > monitoring/tests/rendered/expense-rules.yaml
promtool check rules monitoring/tests/rendered/expense-rules.yaml
promtool test rules monitoring/tests/expense-rules-test.yml
```

## Checks after a deploy

```bash
kubectl -n expense get pods,pvc,svc,targetgroupbinding,job
# mysql-0 2/2, backend 1/1 x2, frontend 2/2 x2, PVC data-mysql-0 Bound (gp3)
kubectl -n expense run curl --rm -it --restart=Never --image=curlimages/curl -- \
  sh -c 'curl -s mysql:9104/metrics | grep ^mysql_up; curl -s frontend:9113/metrics | grep ^nginx_up'
# mysql_up 1, nginx_up 1
helm list -A                                      # kps, blackbox (after phase 3)
kubectl -n monitoring get scrapeconfig,targetgroupbinding,configmap -l app.kubernetes.io/part-of=monitoring
```

Prometheus → Status → Targets:

- `serviceMonitor/expense/{backend,frontend,mysql}/0` and `scrapeConfig/monitoring/blackbox-{public,internal}` are up.
- Rules shows the 8 groups, and `slo:availability:objective` = 0.995.

Grafana: the folder "Expense App" holds 4 dashboards.

## Troubleshooting

| Symptom | Cause | Command |
| --- | --- | --- |
| `deploy/secrets/... still contains CHANGE_ME` | A placeholder is left | edit the file |
| `CreateContainerConfigError` | Secret or a key missing | `kubectl -n expense describe pod <pod>` |
| `ImagePullBackOff` | Wrong repo/tag, Docker Hub rate limit | `kubectl -n expense describe pod <pod>` |
| Backend exits at start: `JWT_SECRET ...` | `JWT_SECRET` missing or under 32 characters | `kubectl -n expense logs deploy/backend` |
| Backend 0/1 Ready | MySQL not ready yet, or the PVC holds users from an older Secret | `kubectl -n expense logs deploy/backend` |
| PVC Pending | No pod scheduled yet (WaitForFirstConsumer), or EBS CSI not running | `kubectl -n expense get pvc,events` |
| `Job mysql-exporter-user did not complete` | `EXPORTER_PASSWORD` empty or contains `'`/`\`, wrong root password | `kubectl -n expense logs job/mysql-exporter-user`; fix, `kubectl -n expense delete job mysql-exporter-user`, run again |
| `kubectl apply -f deploy/app/`: Job `field is immutable` | You changed the Job while the old one still exists (5 min after it finished) | `kubectl -n expense delete job mysql-exporter-user`, apply again |
| `mysql-0` 1/2, `mysql_up 0` | `.my.cnf` password differs from `EXPORTER_PASSWORD` | fix `deploy/secrets/`, apply, `kubectl -n expense delete pod mysql-0` |
| Frontend `CrashLoopBackOff`, log mentions `default.conf` | The image's template rendering tried to write over the ConfigMap file | `NGINX_ENVSUBST_TEMPLATE_DIR` in `app/frontend.yaml` |
| TargetGroupBinding events: target group not found | Name differs from Terraform, or `terraform apply` not done | `aws elbv2 describe-target-groups --names expense-frontend` |
| Phase 3 `no matches for kind "ScrapeConfig"` / `"ServiceMonitor"` | kps (its CRDs) not installed | `kubectl get crd scrapeconfigs.monitoring.coreos.com` |
| ServiceMonitor/ScrapeConfig exists, no target in Prometheus | Label `release: kps` missing, or the Service has no port named `metrics` | `kubectl -n expense get servicemonitor --show-labels` |
| PrometheusRule rejected at apply | Invalid PromQL (the Operator's webhook checks it) | the error names the rule; run the rule tests above |
| `deploy.sh: /usr/bin/env: 'bash\r'` | The file was saved with Windows line endings | `.gitattributes` forces LF: `git checkout -- deploy/deploy.sh` |
