#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

chart=charts/paste-api
namespace=app-lab
kubernetes_version=1.36.4
istio_manifests=infra/cilium-lab/istio
argocd_manifests=infra/cilium-lab/argocd
kubernetes_schemas='https://raw.githubusercontent.com/yannh/kubernetes-json-schema/8f3a9bddccbbf525cf0ec3580f752659011e1fa8/{{.NormalizedKubernetesVersion}}-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}.json'
crd_schemas='https://raw.githubusercontent.com/datreeio/CRDs-catalog/d2e317b7e8745be8edec578f8fab731be1a4a345/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
work_dir=$(mktemp -d)
trap 'rm -rf -- "$work_dir"' EXIT
rendered="$work_dir/paste-api.yaml"

printf '\n== actionlint ==\n'
actionlint

printf '\n== ShellCheck ==\n'
git ls-files --cached --others --exclude-standard -z -- '*.sh' > "$work_dir/shell-files"
mapfile -d '' -t shell_scripts < "$work_dir/shell-files"
shellcheck -- "${shell_scripts[@]}"

printf '\n== Hadolint ==\n'
hadolint Dockerfile

printf '\n== Helm ==\n'
helm lint "$chart" --strict --namespace "$namespace" --kube-version "$kubernetes_version"
helm template paste-api "$chart" --namespace "$namespace" --kube-version "$kubernetes_version" > "$rendered"

printf '\n== kubeconform ==\n'
kubeconform -strict -summary -kubernetes-version "$kubernetes_version" \
  -schema-location "$kubernetes_schemas" -schema-location "$crd_schemas" \
  "$rendered" "$istio_manifests" "$argocd_manifests"

printf '\n== KubeLinter ==\n'
kube-linter lint --config .kube-linter.yaml "$rendered"

printf '\n== Istio ==\n'
istioctl analyze --use-kube=false --namespace "$namespace" --all-namespaces --failure-threshold Warning \
  "$rendered" "$istio_manifests"
