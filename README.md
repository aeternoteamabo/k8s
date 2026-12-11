# paste-api — учебный стенд Kubernetes

`paste-api` принимает текст, сохраняет его в PostgreSQL и возвращает запись по UUID. Приложение получает временные учётные данные PostgreSQL из Vault через Kubernetes Auth. GitHub Actions собирает и тестирует контейнер, публикует его в GHCR и обновляет манифест. Argo CD доставляет новый образ в локальный kind.

## Архитектура

```mermaid
flowchart TD
    Client["Клиент в локальном стенде"] --> Gateway["Cilium Gateway и HTTPRoute :8080"]
    Gateway --> Service["Service paste-api :80"]
    Service --> App["Pod paste-api :8080"]
    App --> Vault["Vault API :8200"]
    App --> DB["PostgreSQL :5432"]
    DB --> PVC["PVC data-postgres-0"]
```

| Namespace | Ресурсы |
| --- | --- |
| `net-lab` | Gateway `web-gateway` и HTTPRoute `paste-api-health` |
| `app-lab` | Deployment, Service и ServiceAccount `paste-api`. ReferenceGrant `allow-paste-api-backend` разрешает маршруту обратиться к Service |
| `db-lab` | StatefulSet `postgres`, Service `postgres`, PVC `data-postgres-0` и одноразовый Job миграции |
| `vault-lab` | Vault с Raft-хранилищем на PVC `data-vault-0` |
| `argocd` | Argo CD Core, AppProject и Application `paste-api` |
| `kube-system` | Cilium, Envoy, Hubble и CoreDNS |

Для клиентского трафика на TCP 8080 политика разрешает Cilium identity `ingress`. Исходящая политика разрешает DNS на UDP/TCP 53, Vault API на TCP 8200 и PostgreSQL на TCP 5432. В упражнении проверены прямой запрос к Service из обычного Pod и TCP-соединение с Vault на порту 8201. Оба запроса получили `DROPPED` в Hubble. Запрос через Gateway и обращения приложения к данным прошли.

## Состав репозитория

| Путь | Назначение |
| --- | --- |
| `app.mjs` | HTTP API и проверки входных данных |
| `db.mjs` | Вход в Vault, кэш временных логинов и параметризованные SQL-запросы |
| `package.json`, `package-lock.json` | Зависимости Node.js и зафиксированные версии |
| `Dockerfile` | Сборка образа с драйвером PostgreSQL |
| `db/migrations/001_create_pastes.sql` | Таблица `public.pastes` и права роли `paste_writer` |
| `k8s/paste-api.yaml` | Deployment и Service |
| `k8s/paste-api-sa.yaml` | ServiceAccount с привязкой к роли Vault |
| `k8s/paste-api-egress.yaml` | Исходящая NetworkPolicy |
| `k8s/paste-api-ingress.yaml` | CiliumNetworkPolicy для входящего трафика от Gateway |
| `.github/workflows/ci.yml` | Сборка, smoke-тест, публикация в GHCR и обновление `image:` |

Argo CD читает каталог `k8s/` из ветки `main` и разворачивает его в `app-lab`. Gateway, HTTPRoute, ReferenceGrant, PostgreSQL, Vault и Job миграции настраивались отдельными командами. При создании нового кластера сначала готовят Cilium и Gateway API, затем PostgreSQL и Vault, после этого миграцию и GitOps-деплой приложения.

## Запуск существующего стенда

Команды выполняются в WSL. Нужны Docker, `kind`, `kubectl`, Git и `jq`.

```bash
k() { kubectl --context kind-cilium-lab "$@"; }

kind get clusters
k get nodes
k -n db-lab get sts,pod,pvc
k -n vault-lab get sts,pod,pvc
k -n argocd get deploy,sts,pod
```

Если PostgreSQL был остановлен, проверь `Bound` у `data-postgres-0` и верни одну реплику:

```bash
k -n db-lab scale sts/postgres --replicas=1
k -n db-lab rollout status sts/postgres --timeout=2m
k -n db-lab exec postgres-0 -- pg_isready -U postgres -d paste
```

Для Vault проверь `Bound` у `data-vault-0`. Если StatefulSet масштабирован до нуля, верни одну реплику. Когда `vault-0` станет `Running`, проверь состояние:

```bash
k -n vault-lab scale sts/vault --replicas=1
k -n vault-lab get pod vault-0
k -n vault-lab exec vault-0 -- vault status
```

Если `Initialized=true` и `Sealed=true`, введи сохранённые ключи из `unseal_keys_b64` по одному, повторяя команду до `Sealed=false`:

```bash
k -n vault-lab exec -it vault-0 -- vault operator unseal
```

После первого запуска ключи сохранялись в WSL под именем `~/.local/state/k8s-lab/vault-init-*.json`. Файл содержит чувствительные данные и хранится вне репозитория. При `Initialized=false` сначала проверь, что Vault подключён к прежнему PVC.

Если Argo CD ранее масштабировали до нуля, верни по одной реплике:

```bash
k -n argocd scale deploy/argocd-redis deploy/argocd-repo-server \
  deploy/argocd-applicationset-controller --replicas=1
k -n argocd scale sts/argocd-application-controller --replicas=1
k -n argocd get application paste-api
k -n app-lab rollout status deploy/paste-api --timeout=2m
```

## PostgreSQL и Vault

`public.pastes` хранит UUID, текст и время создания. Роль `paste_writer` выдаёт `SELECT` и `INSERT` на эту таблицу. Vault подключается к PostgreSQL под `vault_issuer` и создаёт временные логины с членством в `paste_writer`.

| Настройка | Значение |
| --- | --- |
| Подключение Vault к БД | `database/config/paste-postgres` |
| Динамические логины | `database/creds/paste-api`, начальный TTL 15 минут |
| Kubernetes Auth | Роль `paste-api`, ServiceAccount `app-lab/paste-api`, audience `vault` |
| Политика приложения | `read` на `database/creds/paste-api` |
| JWT внутри контейнера | `/var/run/secrets/vault/token` |
| Отзыв логина | `DROP ROLE IF EXISTS "{{name}}";` для сгенерированной роли |

Приложение использует логин из памяти и запрашивает новые учётные данные при первом обращении после 80% меньшего из TTL токена Vault и логина PostgreSQL. В стенде проверены выдача, отзыв и смена логина при работающем Pod.

### Применение миграции через Job

Одноразовый Pod монтирует SQL из ConfigMap и запускает `psql` от роли `postgres`. Для секрета используем ссылку из существующего Pod, если пароль задан через `secretKeyRef`. При другой конфигурации укажи в `PASSWORD_REF` JSON-объект со значениями `name` и `key` временного Secret с паролем миграции в `db-lab`.

```bash
cd ~/k8s-lab/paste-api
k() { kubectl --context kind-cilium-lab "$@"; }

PG_POD=$(k -n db-lab get pod postgres-0 -o json)
PG_IMAGE=$(jq -er '.spec.containers[] | select(.name == "postgres") | .image' <<<"$PG_POD")
PASSWORD_REF=$(jq -c '
  .spec.containers[] | select(.name == "postgres")
  | .env[]? | select(.name == "POSTGRES_PASSWORD")
  | .valueFrom.secretKeyRef // empty
' <<<"$PG_POD")

k -n db-lab create configmap paste-migration-001-sql \
  --from-file=001_create_pastes.sql=db/migrations/001_create_pastes.sql \
  --dry-run=client -o yaml | k -n db-lab apply -f -
```

При заданном `PASSWORD_REF` запусти Job:

```bash
: "${PASSWORD_REF:?Укажи secretKeyRef для пароля миграции}"
JOB=$(k -n db-lab create -o name -f - <<YAML
apiVersion: batch/v1
kind: Job
metadata:
  generateName: paste-migrate-001-
spec:
  backoffLimit: 0
  activeDeadlineSeconds: 90
  ttlSecondsAfterFinished: 600
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      containers:
        - name: migrate
          image: "$PG_IMAGE"
          command: ["psql"]
          args: ["-X", "-w", "-v", "ON_ERROR_STOP=1", "-f", "/migrations/001_create_pastes.sql"]
          env:
            - name: PGHOST
              value: postgres.db-lab.svc.cluster.local
            - name: PGDATABASE
              value: paste
            - name: PGUSER
              value: postgres
            - name: PGCONNECT_TIMEOUT
              value: "5"
            - name: PGPASSWORD
              valueFrom:
                secretKeyRef: $PASSWORD_REF
          volumeMounts:
            - name: sql
              mountPath: /migrations
              readOnly: true
      volumes:
        - name: sql
          configMap:
            name: paste-migration-001-sql
YAML
)

k -n db-lab wait --for=condition=Complete "$JOB" --timeout=2m
k -n db-lab logs "$JOB"
```

Успешная миграция даёт `Complete` и `COMMIT` в логах. Сообщение `relation "pastes" already exists, skipping` ожидаемо при повторном применении.

## Проверка API через Gateway

| Запрос | Результат |
| --- | --- |
| `GET /healthz` | `200` и `{"status":"ok"}`. Проверяет HTTP-процесс |
| `POST /pastes` | `201`, UUID и сохранённый текст. Тело запроса имеет вид `{"body":"текст"}` |
| `GET /pastes/<UUID>` | `200` и запись, либо `404` для отсутствующего UUID |

В примере клиентом выступает уже запущенный `postgres-0`. Запросы обращаются к Cilium Gateway на IP kind-ноды.

```bash
(
  set -euo pipefail

  k() { kubectl --context kind-cilium-lab "$@"; }
  NODE_IP=$(k get node cilium-lab-control-plane \
    -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
  BASE="http://$NODE_IP:8080"

  k -n db-lab exec postgres-0 -- wget -T 10 -qO- "$BASE/healthz"

  BODY='Тестовая запись через Gateway'
  PAYLOAD=$(jq -nc --arg body "$BODY" '{body:$body}')
  CREATED=$(k -n db-lab exec postgres-0 -- \
    wget -T 15 -S -O- --header='Content-Type: application/json' \
    --post-data="$PAYLOAD" "$BASE/pastes")
  PASTE_ID=$(jq -er '.id' <<<"$CREATED")
  LOADED=$(k -n db-lab exec postgres-0 -- \
    wget -T 15 -S -O- "$BASE/pastes/$PASTE_ID")

  jq -e --arg id "$PASTE_ID" --arg body "$BODY" \
    'select(.id == $id and .body == $body) | {id, body, created_at}' <<<"$LOADED"
)
```

## CI/CD и откат

1. `build-and-test` собирает Docker-образ и проверяет `/healthz`. Успешный запуск на `main` публикует образ в GHCR с тегом `sha-<SHA исходного коммита>`.
2. `update-manifest` записывает этот тег в `k8s/paste-api.yaml` и отправляет коммит `Deploy paste-api …` в `main`.
3. Argo CD применяет изменения. Kubernetes завершает rollout, после чего запросы через Gateway обслуживает новый образ.

Argo CD Core в стенде установлен по манифесту `v3.6.3`. `Application/paste-api` использует HTTPS-адрес GitHub и отдельный `AppProject/paste-api`. В `syncPolicy.automated` включены синхронизация и `selfHeal`. Для приватного репозитория используется Secret с доступом на чтение в `argocd`. Приватный пакет GHCR требует ссылки на `imagePullSecrets` в Pod.

Проверка фактического образа:

```bash
k -n argocd get application paste-api
k -n app-lab rollout status deploy/paste-api --timeout=2m
k -n app-lab get deploy paste-api \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

Для учебного отката выбери коммит бота с заменой образа. Сначала проверь его diff. Если это тот релиз, который нужно откатить, верни ссылку на предыдущий образ отдельным коммитом. `[skip ci]` пропускает сборку для коммита отката, а Argo CD применяет новую версию манифеста из Git.

```bash
git pull --ff-only origin main
git log -5 --oneline -- k8s/paste-api.yaml

# Вместо DEPLOY_COMMIT подставь SHA нужного коммита бота.
git show DEPLOY_COMMIT -- k8s/paste-api.yaml
git revert --no-commit DEPLOY_COMMIT
git commit -m "Roll back paste API image [skip ci]" -- k8s/paste-api.yaml
git push origin main
```

После синхронизации сравни тег Deployment с `image:` в Git и сделай `GET /pastes/<UUID>` через Gateway. В упражнении откат проверили по предыдущему тегу и совпадению ответа для той же записи.

## Быстрая диагностика

| Наблюдение | Проверка |
| --- | --- |
| Argo CD долго показывает `Unknown` или `OutOfSync` | `k -n argocd describe application paste-api`. Ищи `Status.Conditions`, фактический SHA и сообщение операции |
| Pod не запускается | `k -n app-lab get pods -l app=paste-api` и `k -n app-lab events --types=Warning` |
| Через Gateway приходит `404` или `503` | `k -n net-lab describe httproute paste-api-health`. Проверь `Accepted`, `ResolvedRefs` и готовность бэкенда |
| Нужно увидеть сетевой запрет | `k -n kube-system exec ds/cilium -c cilium-agent -- hubble observe --verdict DROPPED --last 20` |
| `GET /pastes/<UUID>` отвечает `400` | Проверь формат UUID из ответа `POST` |
| API отвечает `503` | Проверь `vault status`, готовность PostgreSQL и `k -n app-lab logs deploy/paste-api` |
| Job миграции не завершился | `k -n db-lab describe "$JOB"` и `k -n db-lab logs "$JOB"` |

На машине с 8 ГБ RAM лабораторные Deployment Squid, Nginx и демонстрации стратегий можно масштабировать до нуля. Во время практики с SQL можно временно масштабировать компоненты Argo CD до нуля и восстановить их перед деплоем.

## Проверенные упражнения

- Cilium и Hubble, входящие и исходящие политики, Gateway как reverse proxy и Squid как forward proxy.
- PostgreSQL со StatefulSet, PVC, логическим дампом и восстановлением.
- Vault KV, Kubernetes Auth, динамические логины PostgreSQL и SSH-сертификаты.
- RollingUpdate с откатом, Recreate, Blue-Green и Canary.
- CI/CD с GHCR и Argo CD, Job миграции, запись после замены Pod и откат через Git.
