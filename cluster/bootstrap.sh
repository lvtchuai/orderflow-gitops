#!/usr/bin/env bash
# Builds the whole platform on a fresh kind cluster, from this repository.
#
#   ./cluster/bootstrap.sh
#
# What it does by hand, once:
#   1. creates the kind cluster
#   2. restores the Sealed Secrets key, if a backup exists
#   3. installs Argo CD
#   4. applies the root application
# Everything else is then pulled from Git by Argo CD.
#
# Optional environment variables:
#   CLUSTER_NAME         name of the kind cluster (default: orderflow)
#   SEALING_KEY_BACKUP   path to the Sealed Secrets key backup
#                        (default: ~/orderflow-sealing-key.yaml)
set -euo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-orderflow}"
SEALING_KEY_BACKUP="${SEALING_KEY_BACKUP:-$HOME/orderflow-sealing-key.yaml}"
# Keep in sync with targetRevision in apps/argocd.yaml.
ARGOCD_CHART_VERSION="10.20.14"

CONTEXT="kind-${CLUSTER_NAME}"
cd "$(dirname "$0")/.."

# Every kubectl call names its context, so this script can never act on
# another cluster that happens to be the current one.
k() { kubectl --context "$CONTEXT" "$@"; }

echo "==> Cluster '${CLUSTER_NAME}'"
if kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  echo "    already exists, reusing it"
else
  kind create cluster --name "$CLUSTER_NAME" --config cluster/kind-config.yaml
fi
k wait --for=condition=Ready nodes --all --timeout=180s

echo "==> Sealed Secrets key"
if [ -f "$SEALING_KEY_BACKUP" ]; then
  # Restored before the controller exists, so it starts with the old key and
  # can decrypt the SealedSecrets already in Git.
  k apply -f "$SEALING_KEY_BACKUP"
else
  echo "    no backup at ${SEALING_KEY_BACKUP}"
  echo "    the controller will create a new key; existing SealedSecrets must be sealed again"
fi

echo "==> Argo CD (chart ${ARGOCD_CHART_VERSION})"
helm upgrade --install argocd argo-cd \
  --repo https://argoproj.github.io/argo-helm \
  --version "$ARGOCD_CHART_VERSION" \
  --namespace argocd --create-namespace \
  --kube-context "$CONTEXT" \
  --values platform/argocd/values.yaml \
  --wait --timeout 10m

echo "==> Root application"
k apply -f cluster/root-app.yaml

cat <<EOF

Done. Argo CD is now pulling everything else from Git.

  Watch:     kubectl --context ${CONTEXT} -n argocd get applications -w
  Password:  kubectl --context ${CONTEXT} -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
  UI:        kubectl --context ${CONTEXT} -n argocd port-forward svc/argocd-server 8080:443
             then open https://localhost:8080 (user: admin)
EOF
