#!/usr/bin/env bash
# Deploys everything on the cluster from the files in this repo (workstation, Linux).
#
#   deploy/deploy.sh app          phase 2: namespaces, Secrets, the expense app (plain YAML)
#   deploy/deploy.sh monitoring   phase 3: kube-prometheus-stack + blackbox (Helm), our monitoring objects (kubectl -k)
#   deploy/deploy.sh all          app, then monitoring
#
# Contains only file paths: every value is in a YAML file (deploy/app/, deploy/monitoring/,
# deploy/versions.yaml, deploy/secrets/). Safe to run any number of times. See deploy/README.md.
set -euo pipefail

cd "$(dirname "$0")/.."   # repo root, so all paths below are relative to it

SECRETS="expense-mysql-credentials.yaml expense-mysql-exporter-cnf.yaml monitoring-grafana-admin.yaml monitoring-alertmanager-secrets.yaml"

step() { printf '\n==> %s\n' "$*"; }
run()  { printf '+ %s\n' "$*"; "$@"; }
fail() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }
usage() {
  echo "usage: deploy/deploy.sh app | monitoring | all" >&2
  echo "  app         phase 2: namespaces, Secrets, deploy/app/" >&2
  echo "  monitoring  phase 3: kps + blackbox (Helm), deploy/monitoring/objects/ (needs phase 2)" >&2
  echo "  all         app, then monitoring" >&2
  exit 1
}

# Reads charts.<name> from deploy/versions.yaml (plain awk: no yq needed).
chart_version() {
  local v
  v="$(awk -v key="$1:" '$1 == key { print $2; exit }' deploy/versions.yaml)"
  [ -n "$v" ] || fail "deploy/versions.yaml: no version for $1 (expected a line '  $1: <version>' under charts:)"
  printf '%s' "$v"
}

check_cluster() {
  command -v kubectl >/dev/null || fail "kubectl not found (the workstation has it; are you on the laptop?)"
  run kubectl get --raw /readyz || fail "cluster not reachable: aws eks update-kubeconfig --name <cluster> --region <region>"
  echo "cluster reachable: $(kubectl config current-context)"
}

# ---------------------------------------------------------------------------
phase_app() {
  step "app: checks"
  check_cluster
  for f in $SECRETS; do
    [ -f "deploy/secrets/$f" ] || fail "deploy/secrets/$f missing: cp deploy/secrets.example/*.yaml deploy/secrets/ and fill in the values"
    # Comment lines mention CHANGE_ME on purpose; only values count.
    if grep -v '^[[:space:]]*#' "deploy/secrets/$f" | grep 'CHANGE_ME' >/dev/null; then
      fail "deploy/secrets/$f still contains CHANGE_ME: replace every placeholder"
    fi
  done
  echo "deploy/secrets/: 4 files, no CHANGE_ME left"

  step "app: namespaces and Secrets"
  run kubectl apply -f deploy/namespaces.yaml
  run kubectl apply -f deploy/secrets/

  step "app: deploy/app/ (MySQL, backend, frontend, PDBs, target group binding, exporter-user Job)"
  run kubectl apply -f deploy/app/

  step "app: wait until everything is ready"
  run kubectl -n expense rollout status statefulset/mysql --timeout=10m
  run kubectl -n expense rollout status deployment/backend --timeout=10m
  run kubectl -n expense rollout status deployment/frontend --timeout=10m
  run kubectl -n expense wait --for=condition=complete job/mysql-exporter-user --timeout=5m \
    || fail "Job mysql-exporter-user did not complete: kubectl -n expense logs job/mysql-exporter-user (fix, then kubectl -n expense delete job mysql-exporter-user and run again)"
}

# ---------------------------------------------------------------------------
phase_monitoring() {
  step "monitoring: checks"
  check_cluster
  command -v helm >/dev/null || fail "helm not found"
  kubectl get namespace expense >/dev/null 2>&1 || fail "namespace expense missing: run deploy/deploy.sh app first"
  kubectl -n expense get deployment backend >/dev/null 2>&1 || fail "deployment/backend missing in expense: run deploy/deploy.sh app first"
  kubectl -n monitoring get secret grafana-admin alertmanager-secrets >/dev/null 2>&1 \
    || fail "Secrets grafana-admin / alertmanager-secrets missing in monitoring: run deploy/deploy.sh app first"
  [ -r deploy/versions.yaml ] || fail "deploy/versions.yaml not readable"
  KPS_VERSION="$(chart_version kube-prometheus-stack)"
  BLACKBOX_VERSION="$(chart_version prometheus-blackbox-exporter)"
  echo "kube-prometheus-stack $KPS_VERSION, prometheus-blackbox-exporter $BLACKBOX_VERSION (deploy/versions.yaml)"

  step "monitoring: Helm repository prometheus-community"
  run helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
  run helm repo update prometheus-community

  step "monitoring: kube-prometheus-stack (release kps; CRDs, Prometheus, Alertmanager, Grafana)"
  run helm upgrade --install kps prometheus-community/kube-prometheus-stack -n monitoring \
    --version "$KPS_VERSION" -f deploy/monitoring/kps-values.yaml --wait --timeout 10m

  step "monitoring: blackbox exporter (release blackbox)"
  run helm upgrade --install blackbox prometheus-community/prometheus-blackbox-exporter -n monitoring \
    --version "$BLACKBOX_VERSION" -f deploy/monitoring/blackbox-values.yaml --wait

  step "monitoring: our objects (ServiceMonitors, rules, ScrapeConfigs, target group bindings, dashboards)"
  run kubectl apply -k deploy/monitoring/objects/
}

# ---------------------------------------------------------------------------
summary() {
  step "Done"
  if command -v helm >/dev/null; then run helm list -A; fi
  # The domain is written out in the YAML; take it from the public blackbox target.
  local domain
  domain="$(grep -o -m1 'https://expense[.][a-z0-9.-]*' deploy/monitoring/objects/scrapeconfigs.yaml | sed 's|https://expense[.]||')"
  cat <<EOF

App:          https://expense.$domain
Grafana:      https://grafana.$domain        (admin_cidrs only; login from deploy/secrets/monitoring-grafana-admin.yaml)
Prometheus:   https://prometheus.$domain     (admin_cidrs only)
Alertmanager: https://alertmanager.$domain   (admin_cidrs only)

The ALB answers 503 for about a minute, until new pod IPs are healthy in the target groups.
EOF
}

case "${1:-}" in
  app)        phase_app; summary ;;
  monitoring) phase_monitoring; summary ;;
  all)        phase_app; phase_monitoring; summary ;;
  *)          usage ;;
esac
