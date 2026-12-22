#!/usr/bin/env bash
set -euo pipefail

tool_group=${1:?Pass the tool group: lint or security}
bin_dir=${2:?Pass the installation directory}

case "$tool_group" in
  lint|security) ;;
  *)
    printf 'Unknown tool group: %s\n' "$tool_group" >&2
    exit 1
    ;;
esac

if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
  printf 'The tool installer requires Linux x86_64.\n' >&2
  exit 1
fi

mkdir -p -- "$bin_dir"
download_dir=$(mktemp -d)
trap 'rm -rf -- "$download_dir"' EXIT

install_tool() {
  local name=$1 url=$2 checksum=$3 archive_member=${4:-}
  local download="$download_dir/$name.download"
  local binary="$download_dir/$name"

  printf 'Installing %s\n' "$name"
  curl --fail --silent --show-error --location --retry 3 \
    --connect-timeout 10 --max-time 120 --output "$download" "$url"
  printf '%s  %s\n' "$checksum" "$download" | sha256sum --check

  if [[ -n $archive_member ]]; then
    tar -xOf "$download" "$archive_member" > "$binary"
  else
    binary=$download
  fi
  install -m 0755 -- "$binary" "$bin_dir/$name"
}

if [[ $tool_group == security ]]; then
  install_tool gitleaks \
    https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz \
    551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb gitleaks
  exit 0
fi

install_tool actionlint \
  https://github.com/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_linux_amd64.tar.gz \
  8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8 actionlint
install_tool shellcheck \
  https://github.com/koalaman/shellcheck/releases/download/v0.12.0/shellcheck-v0.12.0.linux.x86_64.tar.xz \
  28827970d4166f58329182a0593f506ea54b40e34f18414ff43392baff9dc754 shellcheck-v0.12.0/shellcheck
install_tool helm \
  https://get.helm.sh/helm-v4.3.2-linux-amd64.tar.gz \
  d1c0278d46beab79582d7e50f5b3dc206944ba8e577cde618513fd07daa53983 linux-amd64/helm
install_tool kubeconform \
  https://github.com/yannh/kubeconform/releases/download/v0.8.0/kubeconform-linux-amd64.tar.gz \
  9bc2bffbf71f261128533edaf912153948b7ff238f9a531ae6d34466ec287883 kubeconform
install_tool istioctl \
  https://github.com/istio/istio/releases/download/1.32.1/istioctl-1.32.1-linux-amd64.tar.gz \
  a658dc3b11cfcf765f4c7511a4be6783330825d19c16c2d518cdba6d7d9575ad istioctl
install_tool hadolint \
  https://github.com/hadolint/hadolint/releases/download/v2.16.1/hadolint-linux-x86_64 \
  a61d39d96e6567f80066a978f37374116392ebae7024f1e09130eb1c96402244
install_tool kube-linter \
  https://github.com/stackrox/kube-linter/releases/download/v0.8.3/kube-linter-linux.tar.gz \
  1a6d8419b11971372971fdbc22682b684ebfb7cf1c39591662d1b6ca736c41df kube-linter
