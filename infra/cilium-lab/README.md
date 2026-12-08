# Ресурсы стенда `cilium-lab`

Здесь собраны `requests`, `limits` и резервы kubelet, подобранные по замерам в простое для однонодового стенда. Ресурсы контейнера и Pod’а `paste-api` заданы в [манифесте приложения](../../k8s/paste-api.yaml), который синхронизирует Argo CD.

| Файл | Компоненты |
| --- | --- |
| [`helm/cilium-values.yaml`](helm/cilium-values.yaml) | Cilium agent, Envoy и operator |
| [`helm/vault-values.yaml`](helm/vault-values.yaml) | Vault server |
| [`patches/`](patches/) | Argo CD, PostgreSQL, CoreDNS, local-path-provisioner и kube-scheduler |
| [`kind.yaml`](kind.yaml) | Фрагмент конфигурации Kind с резервами kubelet |

Файлы задают параметры ресурсов для компонентов, установленных по [инструкции стенда](../../README.md). Команды ниже выполняются в WSL из `infra/cilium-lab` и работают с контекстом `kind-cilium-lab`.

## Helm

Найди установленные версии charts в столбце `CHART`. В командах подставь версию без префикса имени chart.

```bash
helm list --kube-context kind-cilium-lab -n kube-system --filter '^cilium$'
helm list --kube-context kind-cilium-lab -n vault-lab --filter '^vault$'
```

Примени значения к существующим релизам на тех же версиях charts. Перезапуск Cilium на единственной ноде может кратко прервать сетевой трафик.

```bash
helm upgrade cilium cilium --kube-context kind-cilium-lab -n kube-system \
  --repo https://helm.cilium.io/ --version '<версия Cilium>' \
  --reuse-values -f helm/cilium-values.yaml --wait --timeout 5m

helm upgrade vault vault --kube-context kind-cilium-lab -n vault-lab \
  --repo https://helm.releases.hashicorp.com --version '<версия Vault>' \
  --reuse-values -f helm/vault-values.yaml
```

Vault использует `OnDelete`. После обновления шаблона проверь, что PVC `data-vault-0` в состоянии `Bound`, и пересоздай только Pod `vault-0`. Когда новый Pod запустится, сделай unseal своей долей и дождись готовности.

## Патчи workload’ов

`kubectl patch --type=strategic --patch-file` меняет ресурсы указанного контейнера в шаблоне существующего объекта. Для предпросмотра можно добавить `--dry-run=server -o yaml`.

| Namespace | Объект | Патч |
| --- | --- | --- |
| `argocd` | `statefulset/argocd-application-controller` | [`patches/argocd-application-controller.yaml`](patches/argocd-application-controller.yaml) |
| `argocd` | `deployment/argocd-applicationset-controller` | [`patches/argocd-applicationset-controller.yaml`](patches/argocd-applicationset-controller.yaml) |
| `argocd` | `deployment/argocd-redis` | [`patches/argocd-redis.yaml`](patches/argocd-redis.yaml) |
| `argocd` | `deployment/argocd-repo-server` | [`patches/argocd-repo-server.yaml`](patches/argocd-repo-server.yaml) |
| `db-lab` | `statefulset/postgres` | [`patches/postgres.yaml`](patches/postgres.yaml) |
| `kube-system` | `deployment/coredns` | [`patches/coredns.yaml`](patches/coredns.yaml) |
| `local-path-storage` | `deployment/local-path-provisioner` | [`patches/local-path-provisioner.yaml`](patches/local-path-provisioner.yaml) |

Применяй патчи по одному и после каждого проверяй rollout. Перед изменением PostgreSQL проверь PVC `data-postgres-0`. Пересоздание единственного Pod’а PostgreSQL кратко остановит доступ к базе.

```bash
kubectl --context kind-cilium-lab -n argocd patch deployment/argocd-redis \
  --type=strategic --patch-file patches/argocd-redis.yaml
kubectl --context kind-cilium-lab -n argocd rollout status deployment/argocd-redis
```

## Kind и kube-scheduler

Для нового стенда добавь фрагмент [`kind.yaml`](kind.yaml) в исходную конфигурацию Kind под `kubeadmConfigPatches`. В существующем стенде перенеси значения `kubeReserved`, `systemReserved` и `enforceNodeAllocatable` в `/var/lib/kubelet/config.yaml` ноды и перезапусти kubelet. Сохрани исходный файл для отката.

Для `kube-scheduler` примени патч к локальной копии static Pod manifest и затем подмени готовый файл внутри ноды. Исходная копия остаётся вне каталога, который отслеживает kubelet.

```bash
node=cilium-lab-control-plane
manifest=/etc/kubernetes/manifests/kube-scheduler.yaml
work=$(mktemp -d)

docker cp "$node:$manifest" "$work/original.yaml" &&
kubectl --context kind-cilium-lab patch --local -f "$work/original.yaml" \
  --type=strategic --patch-file patches/kube-scheduler.yaml -o yaml \
  > "$work/scheduler.yaml" &&
docker cp "$work/scheduler.yaml" "$node:/etc/kubernetes/kube-scheduler.yaml.new" &&
docker exec "$node" mv /etc/kubernetes/kube-scheduler.yaml.new "$manifest"
```

После пересоздания scheduler проверь его готовность и общий бюджет ноды.

```bash
kubectl --context kind-cilium-lab -n kube-system get pod \
  kube-scheduler-cilium-lab-control-plane
kubectl --context kind-cilium-lab describe node cilium-lab-control-plane |
  sed -n '/^Allocated resources:/,/^Events:/p'
```
