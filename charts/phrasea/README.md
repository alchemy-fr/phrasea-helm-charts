# Phrasea Chart

## Phrasea version

`repository.tag` is the Phrasea version to deploy. It has no default value:

```yaml
repository:
  tag: "5.1.0"
```

The version of the chart follows the one of Phrasea: its major and minor numbers are those of the Phrasea version it
targets, its last number (release) is specific to the chart and independent of the Phrasea one. The charts `5.1.0`,
`5.1.1`, `5.1.2`… all target Phrasea 5.1, whatever its patch version: the chart `5.1.2` may deploy Phrasea `5.1.0` as
well as `5.1.7`.

Each chart version declares the Phrasea versions it supports in the `phrasea.alchemy.fr/supported-app-versions`
annotation of its `Chart.yaml`; `appVersion` is only informative. To read them before an upgrade:

```bash
helm show chart oci://ghcr.io/alchemy-fr/phrasea-helm-charts/phrasea --version <chart version>
```

The rendering, so `helm install` and `helm upgrade` too, fails when `repository.tag` is empty or is a version out of
this range. A tag that does not start with `X.Y.Z` (`latest`, `next`, a branch…) is not checked: it is up to you to make
sure that the image is compatible with the chart. To deploy an unsupported version on a development or test stack:

```yaml
repository:
  tag: 5.0.3
  allowUnsupportedTag: true
```

The images with their own tag (`keycloak.image`, `report.image`, `documentation.image`…) are not checked.

### Other images

Every other image defaults to a fixed version in `values.yaml`. Keycloak is part of the set of versions a chart is
tested with: `keycloak.image.tag` is the version of [phrasea-keycloak](https://github.com/alchemy-fr/phrasea-keycloak)
tested with the Phrasea version the chart targets, and is raised with the chart. Keep the default unless you need
another build.

Do not deploy `latest`, nor any other moving tag, in production, for any image:

- `helm upgrade` replaces no pod: the Deployment still reads `:latest`, so Helm sees no change and the new image is
  never pulled;
- with the `IfNotPresent` pull policy each node keeps the image it pulled first: a restarted pod may run the former
  version, and the pods run a different version from one node to another;
- `helm rollback` does not bring the former image back, and the values no longer tell which version is deployed.

To pin an image to its content, write the digest after the version. The tag is then informative, the digest alone
selects the image:

```yaml
keycloak:
  image:
    tag: 26.8.4@sha256:48e8b38399dab590df5b37fbf6441ffbf6e47fb0fea0263bbca9b77361d66049
```

## Databox Mapbox configuration

To enable maps in the Databox client, configure a public Mapbox access token:

```yaml
databox:
  client:
    mapbox:
      token: "pk.REPLACE_WITH_YOUR_PUBLIC_TOKEN"
```

The chart injects this value as `MAPBOX_TOKEN` into the Databox client
container. The client exposes it to the browser at runtime; use a public
`pk.*` token, never a secret `sk.*` token, and restrict its allowed URLs to
your Databox client domains.

The default empty value disables maps. This setting is independent from
`expose.client.mapbox.token`. After updating the token with `helm upgrade`,
recreate the Databox client pods to load the new environment variable.
No image rebuild is needed.

### Ingress controller

Since chart 3.0.0, every Ingress uses the `traefik` IngressClass by default
(ingress-nginx is retired upstream). To keep ingress-nginx, set:

```yaml
ingress:
  className: nginx
```

An empty `className` omits `spec.ingressClassName`, so the cluster default
IngressClass applies.

`ingress.annotations` is added to every Ingress of the chart; the annotations
of each Ingress take precedence. For instance, to attach a Traefik Middleware
to the whole stack:

```yaml
ingress:
  annotations:
    traefik.ingress.kubernetes.io/router.middlewares: my-namespace-my-middleware@kubernetescrd
```

With Traefik, prefer `ingress.middlewares` to `ingress.annotations` to attach
Middlewares: the chart chains, in a single `router.middlewares` annotation, the
IP allowlist Middleware, `ingress.middlewares` and the Middlewares of each Ingress.

### IP allowlist

To restrict every Ingress to some IP ranges:

```yaml
ingress:
  ipAllowlist:
    - 192.0.2.0/24
    - 198.51.100.7
expose:
  client:
    ingress:
      ipAllowlist:
        enabled: false  # keep this Ingress public
keycloak:
  ingress:
    ipAllowlist:
      extra: [203.0.113.0/24]  # added for this Ingress only
```

- With Traefik, each restricted Ingress gets an `ipAllowList` Middleware; with
  ingress-nginx, the `whitelist-source-range` annotation.
- The ingress controller must see the client IP (e.g. PROXY protocol between the
  load balancer and the controller), otherwise every client is rejected.
- The services call each other through their public URLs: the egress IPs of
  the cluster must be in the list.
- Restricted Ingresses get `acme.cert-manager.io/http01-edit-in-place: "false"`:
  the Let's Encrypt HTTP-01 challenges go through a cert-manager Ingress of their
  own, not filtered. The chart issuers use DNS-01 challenges.

The Sockudo `/usage`, `/stats` and `/operator` paths are always denied on
`sockudo.host`. `/usage` can be published on a dedicated host, restricted to its
own list (the global allowlist does not apply):

```yaml
sockudo:
  usage:
    host: "ws-usage.{{ .Values.stack.domain }}"  # default
    ipAllowlist: [192.0.2.0/24]  # empty (default): not published
```

With Traefik, the `nginx.ingress.kubernetes.io/*` annotations of the default
values are ignored: request body size and timeouts are set on the Traefik
entrypoints (`transport.respondingTimeouts`). The Sockudo internal paths
(`/usage`, `/stats`, `/operator`) and the Expose API cache purge (`/purge`) are
denied with a Traefik `Middleware` (`traefik.io/v1alpha1` CRDs required) instead
of the ingress-nginx denylist annotation.

### Parade

Parade is a dependency chart: it does not inherit `ingress.*` nor `nodeSelector`.
Set the same values under `parade`:

```yaml
parade:
  ingress:
    className: traefik  # default
    ipAllowlist: [192.0.2.0/24]
    middlewares: []
  nodeSelector: {}
```

### TLS

You can enable wildcard TLS:

```yaml
ingress:
  tls:
    wildcard:
      enabled: true
      #externalSecretName:
      # or
      crt: |
        ...
      key: |
        ...
```

With `acme.enabled` (and no `externalSecretName`), the Ingresses use the wildcard certificate issued by cert-manager:
`crt` and `key` are not needed.

or configure TLS for each ingress:
```yaml
uploader:
  api:
    ingress:
      tls:
      - secretName: uploader-api-tls-secret
        # Optional:
        # if not provided the hostname will be automatically set
        # with the .Values.uploader.api.hostname value
        host: api.uploader.com
  client:
    ingress:
      tls:
      - secretName: uploader-client-tls-secret
        # Optional:
        # if not provided the hostname will be automatically set
        # with the .Values.uploader.client.hostname value
        host: client.uploader.com
```

### Trusted proxies

The PHP applications and Keycloak take the client IP, scheme and port from the `X-Forwarded-*` headers. Only the ingress
controller should be allowed to set them: the client IP drives the rate limits of Expose, among others. By default, the
PHP applications trust any immediate peer (`security.trustedProxies: "127.0.0.1,REMOTE_ADDR"`) and Keycloak any source
(empty `keycloak.proxyTrustedAddresses`): any pod of the cluster reaching an `*-api-nginx` Service or Keycloak can forge
these headers.

The chart can not guess the addresses of the ingress controller pods. Find them, and the pod CIDR of each node:

```bash
kubectl get pods -n traefik -o wide   # or -n ingress-nginx, -n kube-system (k3s)...
kubectl get nodes -o custom-columns=NAME:.metadata.name,POD_CIDR:.spec.podCIDR
```

Then set the narrowest CIDR covering them: the pod CIDR of the nodes running the ingress controller when it is pinned
to dedicated nodes, the pod CIDR of the cluster otherwise (the node IPs when the controller uses `hostNetwork`). For
instance:

```yaml
security:
  trustedProxies: "10.244.0.0/16"
keycloak:
  proxyTrustedAddresses: "10.244.0.0/16"
```

Keycloak does not understand `REMOTE_ADDR`, hence its own value: set the same CIDR in both.

The pod CIDR of the cluster still covers every pod. The NetworkPolicies of the chart (see below) let only the ingress
controller (and the PHP pods) reach the `*-api-nginx` and Keycloak pods: they narrow down who can forge the headers, and
with them the risk of the default value.

### Admin consoles

By default, the admin consoles are published to anyone, protected only by their own login:

- the MinIO console (`minio-console.<domain>`), whose root login is also the default S3 key of every application;
- the master realm of Keycloak (`/admin/master/…` and `/realms/master/…` of `keycloak.<domain>`), the super admin;
- Mailpit (`mailpit.<domain>`, disabled by default).

`security.adminAllowedSourceRanges` restricts them to some CIDRs (VPN, office…), at the Ingress:

```yaml
security:
  adminAllowedSourceRanges: "203.0.113.0/24,198.51.100.10/32"
```

- With Traefik, the `admin-allowed-source-ranges` Middleware (`ipAllowList`) comes first in the router middlewares
  of these Ingresses, before the IP allowlist one (`ingress.ipAllowlist`): a client must match both.
- With ingress-nginx, these Ingresses get the `nginx.ingress.kubernetes.io/allowlist-source-range` annotation, in place
  of the `ingress.ipAllowlist` one (ingress-nginx takes a single allowlist), unless their own annotations
  (`minio.console.ingress.annotations`, `mailpit.ingress.annotations`, `keycloak.ingress.annotations`) already set
  it, or its `whitelist-source-range` alias: their value then applies.
- The master realm gets its own Ingress, `keycloak-master`, with the paths `/admin/master` and `/realms/master` (and
  the annotations and TLS of the Keycloak Ingress). The realm of the stack (`/realms/phrasea`, `/admin/phrasea/console`)
  stays reachable by everyone. The applications and the configurator reach Keycloak and MinIO through their internal
  Services, not through the Ingress.

Other clients get a 403. The ingress controller must see the IP of the clients: with a cloud LoadBalancer, set
`externalTrafficPolicy: Local` on its Service (or enable the PROXY protocol), otherwise every request comes from a node
IP.

In production, also:

- disable the MinIO console Ingress (`minio.console.ingress.enabled: false`) and reach the console through
  `kubectl port-forward svc/minio-console 9001` when needed;
- change the default Mailpit login (`mailpit.auth`) when Mailpit is enabled.

### NetworkPolicies

Without NetworkPolicy, any pod of the namespace reaches any other one. The data stores do not authenticate their
clients, or all of them with the same account: Elasticsearch over plain HTTP, Redis without password, a single
PostgreSQL superuser and a single RabbitMQ admin. A compromised client pod (exposed to the Internet) would reach them,
and the PHP-FPM port of the APIs (FastCGI: code execution).

`networkPolicy.enabled` (disabled by default) renders NetworkPolicies on two axes:

- ingress: every pod of the release only accepts its legitimate clients;
- egress: the data stores, which need nothing else, only reach the DNS and their own dependencies.

Requirements:

- a CNI enforcing the NetworkPolicies (Calico, Cilium, the CNI of the managed clusters with their network policy
  option enabled…). Without one, the policies are accepted and silently ignored. The kubelet probes are not filtered by
  the usual CNIs (Calico, Cilium): check it for yours;
- the selectors of the ingress controller pods, `networkPolicy.ingressController`, Traefik installed with its Helm chart
  in the `traefik` namespace by default;
- the selectors of the cluster DNS pods, `networkPolicy.dns` (CoreDNS of `kube-system`, `k8s-app: kube-dns`, by
  default), when `networkPolicy.restrictDataStoresEgress` is set (the default).

```yaml
networkPolicy:
  enabled: true
  # ingress-nginx
  ingressController:
    namespaceSelector:
      matchLabels:
        kubernetes.io/metadata.name: ingress-nginx
    podSelector:
      matchLabels:
        app.kubernetes.io/name: ingress-nginx
```

With k3s, Traefik runs in `kube-system`: `kubernetes.io/metadata.name: kube-system`. Helm merges these maps with the
defaults: to drop a label of a default selector, set it to `null`. An empty selector (`{}`) matches every namespace or
pod, a missing `namespaceSelector` only the namespace of the release. Find the labels with
`kubectl get pods -A -l app.kubernetes.io/name=traefik --show-labels` (or `ingress-nginx`, `k8s-app=kube-dns`). An ingress
controller using `hostNetwork` can not be selected by labels: the requests then come from the node IPs.

A `phrasea-default-deny-ingress` policy denies every incoming connection to the pods of the release
(`app.kubernetes.io/instance` and `app.kubernetes.io/part-of: phrasea`, see "Pod labels"), then one policy per rendered
component allows its clients, designated by their `phrasea.alchemy.fr/role` (and `phrasea.alchemy.fr/app`):

| Destination (pod port)                              | Allowed clients                                                                       |
|-----------------------------------------------------|---------------------------------------------------------------------------------------|
| `<app>-api-nginx` :80                               | ingress controller; for Expose, its `php` pods (cache purge)                          |
| `<app>-api-php` :9000                               | `nginx` of the same application                                                       |
| clients, `dashboard` :3000, documentation :80       | ingress controller                                                                    |
| `keycloak` :8080                                    | ingress controller, `php`, Databox `client` (ticketing), parade pods, `networkPolicy.extraKeycloakClients` |
| `postgresql` :5432                                  | `php`, `keycloak`, `report-api`, `interactive-pod`, parade pods                       |
| `rabbitmq` :5672                                    | `php`, `interactive-pod`, `indexer` (s3_amqp), `minio` (bucket notifications)         |
| `rabbitmq` :15672 (management)                      | `php` (configurator)                                                                  |
| `redis` :6379                                       | `php`                                                                                 |
| Elasticsearch :9200                                 | Databox `php`, `elasticsearch-setup` Job                                              |
| Elasticsearch :9300                                 | the Elasticsearch nodes                                                               |
| `minio` :9000 (S3)                                  | ingress controller, `php`, `indexer`                                                  |
| `minio` :9001 (console)                             | ingress controller                                                                    |
| `sockudo` :`sockudo.servicePort`                    | ingress controller; `php` when `sockudo.serverSide.internal`                          |
| `report-api` :80                                    | `php`                                                                                 |
| `similarity-embedder`, `face-recognition` :8000, `tika` :9998 | Databox `php`                                                               |
| `mailpit` :8025 (UI)                                | ingress controller                                                                    |
| `mailpit` :1025 (SMTP)                              | `php`, `keycloak`, parade pods                                                        |

Every other pod of the release (workers, schedulers, indexer, Jobs, interactive pod) accepts no connection. The
applications reach each other, and MinIO (`S3_ENDPOINT`), through their public URLs: these requests come from the
ingress controller, already allowed. The migrate hook Jobs (`<app>-migrate`, `configurator-migrate`,
`configurator-post-upgrade`) run under the policies already installed, with the `php` role. The Elasticsearch sub-chart keeps its own `networkPolicy` disabled: the chart
renders the `elasticsearch` policy, selecting the pods by `app: <clusterName>-<nodeGroup>` and `release`.

With `networkPolicy.restrictDataStoresEgress` (the default), `postgresql`, `redis`, `rabbitmq`, `minio`,
Elasticsearch, `sockudo`, `report-api`, `similarity-embedder`, `face-recognition`, `tika` and `mailpit` only reach the
DNS, plus:

- `minio`: `rabbitmq` :5672 (bucket notifications), or any destination on `rabbitmq.port` with an external RabbitMQ;
- Elasticsearch: the other nodes on :9300;
- `report-api`: `postgresql` :5432, or any destination on `postgresql.port` with an external PostgreSQL.

Mailpit captures the mails without relaying them. The egress of the applications, Keycloak, the clients and the Jobs
is not restricted: they call external services (Sentry, New Relic, Matomo, Phraseanet, JIRA, AWS ECR, SMTP, identity
providers, external S3) and the public URLs of the stack. The components provided outside of the chart
(`postgresql.enabled: false`, external Elasticsearch, managed RabbitMQ, S3) get no policy.

The NetworkPolicies add up: to let another client in (monitoring, backup, the asset HTTP server of the indexer…), add
your own policy allowing it. The pods of the sub-charts (parade) are left out of the default deny; when parade is
enabled, its pods (`app.kubernetes.io/name: parade`, or `parade.nameOverride`) may reach Keycloak through its internal
URL (`parade.keycloakBootstrapJob.keycloakInternalUrl`), the bundled PostgreSQL (their own database) and the Mailpit
SMTP.
Other Keycloak clients go in `networkPolicy.extraKeycloakClients`, a list of NetworkPolicyPeer:

```yaml
networkPolicy:
  extraKeycloakClients:
    - podSelector:
        matchLabels:
          app.kubernetes.io/instance: phrasea   # the release name
          app.kubernetes.io/name: my-app
```

## [Optional] Install cert-manager

We need to replicate tls secret across namespaces, so they can be used in all ingresses.

```bash
helm repo add emberstack https://emberstack.github.io/helm-charts
helm repo update
helm upgrade --install reflector emberstack/reflector
```

Follow: https://cert-manager.io/docs/installation/helm/

Install Gandi webhook:

```bash
helm upgrade --install webhook-gandi cert-manager-webhook-gandi \
    --repo https://bwolf.github.io/cert-manager-webhook-gandi \
    --namespace cert-manager \
    --set features.apiPriorityAndFairness=true \
    --set image.repository=barsanet/cert-manager-webhook-gandi \
    --set image.tag=0.2.0-go1.20 \
    --set logLevel=6
```

Check the logs

```bash
kubectl get pods -n cert-manager --watch
kubectl logs -n cert-manager cert-manager-webhook-gandi-XYZ
```

## Shutdown stack (while keeping data)

Change the:

```yaml
stack:
  running: false
```

Restore stack:

The `pre-upgrade` hooks run before the workloads of the release start. If the infrastructure is embedded in the chart
(PostgreSQL, RabbitMQ, Minio, Keycloak or Elasticsearch enabled), it is not running yet at that point: restart the
stack without the migrate Jobs first.

```yaml
stack:
    running: true
    runMigrations: false
```

Now `helm upgrade`! Then set `runMigrations` back to `true` and `helm upgrade` again, now or with your next version:
the migrate Jobs converge, so this upgrade only provisions and migrates what is missing (nothing when the image tag
did not change), and can be run again safely.

With an external infrastructure, a single `helm upgrade` with `running: true` is enough.

## Install and upgrade Jobs

The install and upgrade steps run as Helm hook Jobs, one per component, named `<component>-migrate`: `configurator`
(weight 0), then `databox`, `expose` and `uploader` (weight 1). Each one runs `bin/migrate.sh` in the image of the
component (see `doc/tech/Deployment/migrate.md` in the Phrasea repository): the images must be the ones of Phrasea 5.1
or later, whose `bin/migrate.sh` also installs an empty database.

The script converges on the state of its database: it installs an empty one and migrates an installed one. The same
Job therefore serves both operations, and can be run again safely (it is retried 3 times). It never drops anything: a
database holding tables but no recorded migration is only completed when its schema matches the mapping (an
installation interrupted after the schema creation), and refused otherwise. An installation killed during the schema
creation itself is refused too: drop that database (it holds no data yet) and run the Job again.

| Operation      | Helm hook      | Enabled by                                                |
|----------------|----------------|-----------------------------------------------------------|
| `helm install` | `post-install` | `stack.running` and `stack.runSetups`                     |
| `helm upgrade` | `pre-upgrade`  | `stack.running` and `stack.runMigrations`                 |
| `helm upgrade` | `post-upgrade` | same, the configurator only (`configurator-post-upgrade`) |

- On install the Jobs are `post-install` hooks: a Helm `pre-install` hook runs before any resource of the release
  exists and cannot reach the infrastructure embedded in the chart. They run after `elasticsearch-setup` (-5), before
  `create-databox-target` (10) and the fixtures (15).
- On upgrade they run with the new images while the previous version is still serving: the migrations of a release
  must stay compatible with the version it replaces.
- The configurator runs before the apps: it creates the resources they depend on. `configurator.presets` reaches it
  through `CONFIGURATOR_PRESETS`.
- Each Job waits for PostgreSQL (and Elasticsearch on a Databox installation) up to `stack.migrations.waitTimeout`
  seconds (`MIGRATE_WAIT_TIMEOUT`), then fails. The configurator waits for the services it provisions (RabbitMQ, S3,
  Keycloak) up to `configurator.serviceWaitTimeout` seconds.
- On upgrade the configurator runs a second time, as a `post-upgrade` hook (`configurator-post-upgrade` Job): a
  `pre-upgrade` hook still reads the ConfigMaps and Secrets of the previous release, so only that second run pushes
  the values changed by the upgrade (URLs, mailer, credentials...) to Keycloak, RabbitMQ and the buckets.
- When the upgrade starts the embedded RabbitMQ on a new volume (`rabbitmq.persistence.generation` changed, see
  [RabbitMQ 3.7 → 4.3](#rabbitmq-37--43)), the `pre-upgrade` run leaves RabbitMQ alone: the RabbitMQ in place is about
  to be replaced by an empty one, and may be a version the configurator refuses. The `post-upgrade` run configures the
  new one. The chart reads the running RabbitMQ Deployment to know it (`lookup`), which `helm template` and
  `--dry-run` can not do.

## Similarity search, face recognition and text extraction

The Databox "Similarity", "Face Recognition" and "Text extraction" integrations rely on three self-hosted services,
disabled by default.

```yaml
similarityEmbedder:
  enabled: true

faceRecognition:
  enabled: true

# Official Apache Tika image (~1 GB, Tesseract OCR included)
tika:
  enabled: true
```

The Databox API and worker then reach them through `similarityEmbedder.url` / `faceRecognition.url` / `tika.url`.
The similarity search (kNN on dense vectors) requires Elasticsearch >= 8.12.
Backfill the existing assets with `bin/console app:similarity:index` and `bin/console app:face-recognition:index`
from the interactive pod or a worker pod.

## Pod labels

Every pod of the chart (Deployments, StatefulSets, Jobs and CronJobs) carries labels to select it in
NetworkPolicies, monitoring or tooling rules:

| Label                        | Value                                                                    |
|------------------------------|--------------------------------------------------------------------------|
| `app.kubernetes.io/instance` | The release name: selects the pods of one release only                   |
| `app.kubernetes.io/part-of`  | `phrasea`                                                                |
| `phrasea.alchemy.fr/role`    | The network role of the pod (see below)                                  |
| `phrasea.alchemy.fr/app`     | `databox`, `expose` or `uploader`, on the pods of an application         |
| `tier`                       | The component (`databox-api-php`, `keycloak`, `databox-migrate`...)      |

Roles:

- `php`: the PHP pods of the applications and of the configurator, which reach PostgreSQL, RabbitMQ, Redis,
  Keycloak...: `<app>-api-php`, `<app>-worker*`, `<app>-scheduler`, the migrate Jobs (`<app>-migrate`,
  `configurator-migrate`, `configurator-post-upgrade`), the `<app>-import-fixtures` and `create-databox-uploader-target`
  Jobs,
  the `matomo-phraseanet-sync` CronJob;
- `nginx`: `<app>-api-nginx`;
- `client`: `databox-client`, `expose-client`, `uploader-client`, `dashboard`, `phrasea-documentation`;
- `indexer`: the Databox indexer instances;
- `job`: `elasticsearch-setup`, `elasticsearch-cleanup`, `ecr-token-refresh-init` and the `ecr-token-refresher` CronJob;
- otherwise the name of the component: `keycloak`, `postgresql`, `rabbitmq`, `redis`, `minio`, `sockudo`,
  `report-api`, `mailpit`, `similarity-embedder`, `face-recognition`, `tika`, `interactive-pod`.

The pods of the documentation keep their `app: phrasea-documentation` label (with `tier: documentation`), the other
pods have `app: phrasea`. The Elasticsearch sub-chart keeps its own labels (`app: elasticsearch9-databox-master`,
`release`, `chart`).

## Upgrade notes

### Chart 3.0

The chart now requires the Phrasea 5.1 images or later. The 4.4.x images are no longer supported: they still need the
former databox CronJobs, Zippy, Soketi and Elasticsearch 7, removed below. Neither are the 5.0.x ones: their
`bin/migrate.sh` does not install an empty database, see [Install and upgrade Jobs](#install-and-upgrade-jobs).

`repository.tag` no longer defaults to `latest`: set it to a version supported by the chart, see
[Phrasea version](#phrasea-version).

Other behaviour changes:

- `keycloak.realm.loginRegistrationAllowed` now defaults to `false`.
- The Sockudo ingress is enabled by default (realtime notifications).
- `databox.api.config.secrets.secretKey` is stored in the `databox-worker-secrets` Secret.
- `elasticsearch.url` now defaults to the subchart service in `values.yaml`: remove an empty `elasticsearch.url:` from your values.
- Defaults now live in `values.yaml` only, templates no longer fall back on them. An empty key in your values
  (e.g. `region:` copied from the 2.x `values.yaml`) overrides the default: remove it or set a value.
  The S3/CloudFront regions are required and fail the rendering when empty.
- `stack.runSynchronize` is removed: the configuration is synchronized by the configurator migrate Job, before
  and after the upgrade (`stack.runMigrations`), see [Install and upgrade Jobs](#install-and-upgrade-jobs).
- Keycloak and the report API are no longer built with the Phrasea images: they come from
  `keycloak.image` and `report.image` (public ECR by default) instead of `repository.baseUrl` / `repository.tag`.
- `keycloak.image.tag` defaults to a fixed version instead of `latest`: remove a `tag: latest` from your values to
  follow the version tested with the chart, see [Other images](#other-images). The images of the interactive pod and
  of the ECR token refresher are fixed too, and can be changed with `interactivePod.image` and
  `ecrTokenRefresher.image`.
- The databox `daily` and `hourly` CronJobs (`databox.cronJob`) are replaced by Symfony Scheduler: the
  `databox-scheduler`, `expose-scheduler` and `uploader-scheduler` StatefulSets (`databox.scheduler`,
  `expose.scheduler`, `uploader.scheduler`) run the worker image with `WORKER_PRIORITIES=scheduler_main`, always with a
  single pod. Without `databox-scheduler`, the scheduled automations never run. Remove `databox.cronJob` from your
  values. `stack.schedulerOffset` shifts every periodic task by this number of seconds, so that stacks sharing the same
  resources do not run them at the same time.
- Zippy is removed: Expose and Databox build their ZIP archives themselves. Remove the `zippy`, `databox.zippy` and
  `expose.zippy` keys from your values, and the `zippy.<domain>` DNS entry.
- The Databox, Expose, Uploader and dashboard clients are Next.js servers listening on port 3000: the former nginx
  client images (listening on port 80) are no longer supported. `databox.client.port` is removed. The headers formerly
  set by their nginx (HSTS, `X-Robots-Tag`, `X-Content-Type-Options`) are no longer emitted: set them on the ingress.
- The clients send a Content Security Policy restricting the scripts to the nonce of each response, only reported
  (`Content-Security-Policy-Report-Only`) while `security.csp.reportOnly` is true, the default. Before enforcing it,
  list in `security.csp.extraSources` any host serving files to the pages outside the stack (CDN other than the
  CloudFront URLs, external logo…). The violations and the browser errors reach Sentry through the `/api/relay` route of
  the clients, rate limited by `sentry.frontend.tunnelRateLimitPerIp` and `sentry.frontend.tunnelRateLimitGlobal`.
- `matomo.disableCookies` now applies to every client, not only Databox.
- `expose.api.subnet` is removed: the Expose API nginx no longer reads `PS_SUBNET` (`/purge` only refuses the requests
  relayed by a proxy).
- The pods no longer mount a ServiceAccount token (`automountServiceAccountToken: false`, and
  `elasticsearch.rbac.automountToken: false` for the subchart), except those of the `ecr-token-refresher`, whose Role
  now only reads and patches the pull Secret named by `ecrTokenRefresher.secretName` (plus `create`, which Kubernetes
  cannot restrict by name) instead of every Secret of the namespace.

### APP_SECRET

The Databox, Expose and Uploader APIs now get their Symfony `APP_SECRET` from the `<app>-app-secret` Secret, created
from `databox.appSecret.value`, `expose.appSecret.value` and `uploader.appSecret.value` (required for each enabled app),
or taken from the existing Secret named by `<app>.appSecret.externalSecretName` (key `APP_SECRET`).

Until now, the `APP_SECRET` committed in each `*/api/.env` (shipped in the images, hence public) signed the URI JWTs
(asset downloads, publication archives, Phraseanet tokens). Set a distinct random value per app and per instance, e.g.
`openssl rand -hex 32`: the URLs signed with the former value stop working once the new pods are running.

### Allowed file types and upload limits

The allowed file types (`ALLOWED_FILE_TYPES`) keep their `type(.ext1,.ext2),…` format, but each entry is now a
couple: an upload is accepted when one entry matches its MIME type **and** lists its extension, and the content of the
file must match its declared type. A main type wildcard (`*/*`) fails every upload, and an extension listed under a type
its files are not of (`.indd`, `.ai` or `.html` under `image/*` or `application/*`, `.mxf` or `.m4a` under `video/*`…)
is refused, with a message naming it.

Databox, Uploader and Expose now share `storage.allowedFileTypes`: `databox.allowedFileTypes`,
`uploader.allowedFileTypes` and `expose.allowedFileTypes` are empty by default and only override it for one application.
A value you set on them still applies, and keeps that application out of the new default: rewrite it the same way, or
remove it. The default list is the former Expose one (the Databox types plus the output formats of the renditions:
`.tiff`, `.apng`, `.ogv`, `.oga`), plus `.xml`, `.wma`, and `.htm`/`.html` under `text/*`; `.indd` and `.indt` move to
`application/x-indesign`, and the misplaced `.html`/`.htm` (`application/*`), `.mxf` and `.m4a` (`video/*`) entries
are dropped (`.mxf` stays under `application/*`, `.m4a` under `audio/*`). The types of Expose must cover what Databox
publishes: its types plus the output formats of the renditions. `storage.allowedFileTypes: ""` with no override
accepts every file.

`storage.preferredFileTypes` (`PREFERRED_FILE_TYPES`, read by every API and worker) gives the usual type of the
extensions for which the MIME database gives another type first, or none (a `.indd` sent without type is an
`application/x-indesign` file). If you override it, start from its default.

Other storage defaults:

- `<app>.s3MaxObjectSize` defaults to 5 TiB, the largest object S3 accepts (formerly 48.8 TiB).
- `databox.maxUploadFileSize` and `expose.maxUploadFileSize` (100 GiB by default) bound the size of an uploaded file;
  the uploader reads it from the stack configuration (`uploader.max_upload_file_size` in `globalConfig.content`).
  Raise them before upgrading if larger files are sent.
- `<app>.multipartUploadRateLimit` (60 upload requests per minute and per user) and `<app>.multipartUploadMaxPending`
  (20 uploads in progress per user) answer `429` beyond.
- `databox.api.config.cloudFront.ttl` and `expose.api.config.cloudFront.ttl` default to 3600 seconds (formerly 86400):
  a signed URL stays valid for its whole TTL, even once its user has lost access to the file.

### Databox workers

Databox has five new Messenger transports, so that long jobs no longer delay the fast messages: `heavy`, `heavy_low`,
`bulk`, `bulk_heavy` and `bulk_heavy_low` (see `doc/tech/Databox/workers.md` in the Phrasea repository). The databox
worker image consumes them all by default (`p1 p1,p2,bulk p1,p2,heavy,heavy_low,bulk,bulk_heavy,bulk_heavy_low task`:
4 programs of one process each), within the same `databox.worker.resources`: each process has its own PHP memory
limit, give the pod room for them.

`<app>.worker.priorities` overrides `WORKER_PRIORITIES` (receivers separated by `,` in priority order, `:N` processes),
and `<app>.worker.extraDeployments` adds worker Deployments (`<app>-worker-<name>`) with their own priorities, replicas
and resources, e.g. to run the heavy jobs apart:

```yaml
databox:
  worker:
    priorities: "p1 p1,p2,bulk task"
    extraDeployments:
      - name: heavy
        priorities: "p1,p2,heavy,heavy_low,bulk,bulk_heavy,bulk_heavy_low:2"
        resources:
          requests:
            cpu: "500m"
            memory: "2Gi"
          limits:
            cpu: "4000m"
            memory: "8Gi"
```

Every transport must be consumed by at least one Deployment: the messages of a transport nobody consumes pile up in
RabbitMQ and the assets are never processed.

The workers wait at startup for RabbitMQ to accept their vhost (300 seconds at most) instead of failing in a loop on a
fresh install.

`databox.api.config.maxRenditionBuildTime` (3600 seconds) caps the `timeout` of the ffmpeg modules and of
`document_to_pdf`: a rendition definition asking for more is refused. `databox.api.config.exportDownloadConcurrency`
(8) sets the files an export downloads at once.

`databox.api.config.fileTypeFamilies` (`FILE_TYPE_FAMILIES`) forces the family of the renditions (`image`, `animation`,
`video`, `audio`, `document`, `unknown`) of some MIME types, for a type Databox does not know or to send a type to
other transformations: `application/x-xfig(unknown),application/vnd.visio(document)`. An invalid entry stops the API
and workers at boot. Run `bin/console fos:elastica:populate` after changing it, for the `@family` attribute of the
existing assets.

`databox.api.config.searchHighlight` trades the cost of the asset search highlight against its precision: by default
only the attribute fields the query searches are highlighted, without fuzziness. `enabled: false` disables it,
`allAttributes: true` highlights every attribute field (`attrs.*`), `fuzziness` (`none`, `query` or an Elasticsearch
fuzziness such as `1` or `AUTO:5,100`) and `prefixLength` tune the approximate words highlighted, and
`maxAnalyzedOffset` caps the characters of each value analyzed (`0`: the index setting).

### RabbitMQ delivery timeouts

RabbitMQ closes the channel of a worker and redelivers its message when it is not acknowledged within the delivery
timeout of its queue (30 minutes by default). After Phrasea 5.0, the configurator migrate Job sets a
`consumer-timeout` policy per queue on the databox, expose and uploader vhosts, from 1 minute (`p1`, `p2`) to 4 hours
(`heavy`…) and 24 hours (`task`): see `doc/tech/Databox/workers.md` in the Phrasea repository for the defaults.

`rabbitmq.consumerTimeouts` (`RABBITMQ_CONSUMER_TIMEOUTS`) overrides them: entries separated by spaces,
`<application>/<queue>=<seconds>`, `<application>/*=<seconds>` for the queues not listed, `0` for no policy.

```yaml
rabbitmq:
  consumerTimeouts: "databox/heavy_low=28800 expose/p1=7200"
```

- RabbitMQ only accepts these policies from 3.12: on an older server (external, or a `rabbitmq.image` kept on a former
  version, see [RabbitMQ 3.7 → 4.3](#rabbitmq-37--43)), the configurator migrate Job fails with "RabbitMQ X is not
  supported". Upgrade it first.
- From 4.3, RabbitMQ only applies them to quorum queues: the queues of Phrasea are classic queues, so a message is no
  longer redelivered after a delay, whatever its handling time, but stays with its worker until it is acknowledged or
  its connection closes (a worker pod restarted). The policies are still set, without effect.
- Raising `databox.api.config.maxRenditionBuildTime` may require raising the timeouts of `heavy`, `heavy_low` and their
  bulk counterparts.
- Only the policy with the highest priority applies to a queue, and the ones of the configurator have priorities 0
  and 1: add `consumer-timeout` to your own policies on these vhosts.
- Without `configurator.configure.rabbitmq`, no policy is set: set them yourself.

### Private network calls

The calls of the applications to a host resolving to a private address are refused, but for the URLs of the stack:

- Databox integrations (Phraseanet, Expose, LLM providers of the AI describer…): only `databox.api.config.phraseanet.baseUrl`,
  `expose.api.baseUrl` and the origins of `databox.api.config.integrationPrivateOrigins`;
- Databox webhooks: only the origins of `databox.api.config.webhookPrivateOrigins`;
- Uploader target notifications: only `databox.api.baseUrl` and the origins of
  `uploader.api.config.targetPrivateOrigins`.

List there, comma separated (`https://phraseanet.internal`), the in-cluster or private network services they must reach
(an Ollama server, a Phraseanet on the private network…).

### Clients

- `<app>.client.allowIndexing` (and `dashboard.client.allowIndexing`) sets whether the search engines may index the
  client (`robots.txt` and robots meta tag): only Expose by default. The link previews of the shares work either way.
- `matomo.cookieConsent` (true by default) asks the visitor before setting the Matomo cookies.
- `dashboard.links` shows the tiles of the Parade, Consent, Lend and Order clients and of the documentation (defaults
  to `documentation.baseUrl` when `documentation.enabled`), each hidden while its URL is empty.
- `<app>.api.phpFpm` sizes the PHP-FPM pool of the API pods (12 processes by default, for a 2Gi pod): keep
  `maxChildren` x 132M + 256M of opcache under the memory limit of the pod.
- `stack.cookieDomain` (`PHRASEA_COOKIE_DOMAIN`, `stack.domain` by default) is the parent domain of the clients, on
  which the theme and the light / dark appearance chosen in one of them are shared with the others through cookies.
  Set it to the common parent of your client hostnames when they are not under `stack.domain`, or empty it to let each
  client keep its own choice.
- `databox.desktopApp` configures Databox Desktop, the desktop app behind "Open on my computer": the configurator
  creates its public OAuth client `databox.desktopApp.clientId` (`databox-desktop`, PKCE, loopback redirect; empty: no
  client), and `databox.desktopApp.downloadUrl` is the download page offered when the app is not installed.
- `databox.client.ticketing.jira.defaultAssignee` proposes an assignee in the "Report an issue" form: an email or a
  JIRA id.
- The realm is now displayed as "Phrasea Identity" (`keycloak.realm.htmlDisplayName`), applied by the configurator at
  the next install or upgrade.
- `keycloak.realm.themeCssUrl` (`KC_THEME_CSS_URL`, `/api/keycloak-theme` of the Dashboard by default) gives the
  login pages and the Account console of Keycloak the look of Databox (organisation theme and logo). It is passed
  only when the Dashboard is enabled, which serves it, and must be reachable by the browsers that open Keycloak.
  When `stack.cookieDomain` also covers the Keycloak hostname, these pages follow the theme and appearance chosen in
  the clients.
  `keycloak.realm.loginCssBackground` and `keycloak.realm.loginCssLogoBackground` are now empty by default: when set,
  they override the background and the logo of this stylesheet. Empty them if you kept the former defaults
  (`#f1f1f1` and `url('../../img/logo.png') no-repeat 40% 65%`), or the theme loses its own background and logo.

### Phrasea 4.x → 5.0 data

- Back up the databox, expose and uploader databases first: several migrations of Phrasea 5.0 are irreversible.
- Once the migrate Jobs are done, recompute the collection access table, then rebuild the indexes (see
  [Elasticsearch 7.17 → 9](#elasticsearch-717--9)), from the interactive pod or a databox worker pod. A migration
  deletes the "everyone" rows of this table and only the recomputation brings back the valid ones: until then, the
  collections shared with everyone are missing from the collection tree of the users who do not reach them otherwise.

  ```bash
  bin/console app:collection:recompute-access
  ```

- The APIs only accept the access tokens whose audience includes their application. The migrate Jobs give the clients
  of the stack the client scope of each API (`databox-api`, `expose-api`, `uploader-api`); the Keycloak clients
  created by hand (scripts, MCP clients, integrations…) must get it as a default client scope, otherwise their calls
  answer `401 Invalid token.`

### Server-Timing header

`serverTiming.enabled` (`SERVER_TIMING_ENABLED`, false by default) makes the PHP APIs send a `Server-Timing` header
(`app`, and `es` for Databox) and log these timings with their "Slow request" entries; `serverTiming.db` adds `db`,
the time and number of the SQL queries. Up to Phrasea 5.0 the APIs always sent this header: enable it to keep it.

### Soketi → Sockudo

Soketi is no longer maintained: the WebSocket server is now [Sockudo](https://github.com/sockudo/sockudo)
(`ghcr.io/sockudo/sockudo`), which speaks the same Pusher protocol. Everything named after Soketi is renamed, with no
fallback on the old names:

- the `soketi` values become `sockudo` (`sockudo.host`, `sockudo.appId`, `sockudo.key`, `sockudo.secret`,
  `sockudo.serverSide.*`, `sockudo.ingress.*`...). `soketi.app.mode` and `soketi.app.command` are removed.
- the public host defaults to `ws.<domain>`: update your DNS and TLS certificates, or set `sockudo.host` to the
  former `soketi.<domain>`.
- the `soketi` ConfigMap, Secret and Service become `sockudo`, and the `SOKETI_*` variables `SOCKUDO_*`.
- `sockudo.externalSecretName` names an existing Secret holding `SOCKUDO_SECRET`.

`sockudo.appId`, `sockudo.key` and `sockudo.secret` must all be set: otherwise Sockudo keeps the demo app of its
bundled configuration. Sockudo serves `/usage` and `/stats` on the app port: the `sockudo-internal-paths` Ingress denies
them (and `/operator`) on the public host.

### Elasticsearch 7.17 → 9

The bundled Elasticsearch is now 9.1.4, run by the last release of the Elastic subchart (8.5.1), with its security
enabled (see [Elasticsearch authentication](#elasticsearch-authentication)).

Elasticsearch 9 cannot start on the data of a 7.x node: the default `elasticsearch.clusterName` becomes
`elasticsearch9-databox`, so that the new StatefulSet starts on a new PVC. The former StatefulSet is removed by the
upgrade and its PVC (`elasticsearch-databox-master-elasticsearch-databox-master-0`) is kept: delete it once the new
cluster is populated. If you set `elasticsearch.clusterName` in your values, change it as well (or delete the PVC).

Rebuild the indexes after the upgrade, from the interactive pod or a databox worker pod:

```bash
bin/console fos:elastica:populate
```

An external Elasticsearch (`elasticsearch.enabled: false`) must be upgraded to 9.x as well (8.12 at least for the
similarity search).

A stack already running a 5.0 pre-release must rebuild the `asset` index as well: its new `attributeValues` field
applies the asset rights of `GET /attributes?definition=`, which returns no value until the index is repopulated.

```bash
bin/console fos:elastica:populate --index=asset
```

### Elasticsearch authentication

The asset rights are applied inside Elasticsearch: anyone reaching the cluster could read every workspace. The bundled
Elasticsearch now runs with its security enabled, without TLS (plain HTTP inside the cluster), as in the docker compose
stack:

- `elasticsearch.secret.password` is the password of the `elastic` superuser, only used by the readiness probe and the
  new `elasticsearch-setup` Job. Set it: left empty, the subchart would generate a new one at each upgrade.
- `elasticsearch-setup` (post-install and post-upgrade hook, also pre-upgrade when Elasticsearch is already up) creates
  or updates the user of the applications, `elasticsearch.username` (`databox` by default) with
  `elasticsearch.password`, and its role: every privilege on the indices starting with `elasticsearch.indexPrefix`
  (every index when it is empty), `monitor` on the cluster.
- The Databox API, workers, scheduler and Jobs get `ELASTICSEARCH_USERNAME` and `ELASTICSEARCH_PASSWORD` from the
  `databox-elasticsearch` Secret, or from the existing Secret named by `elasticsearch.externalSecretName`.
- Without transport TLS, Elasticsearch only starts with the single-node discovery (`discovery.type: single-node`, and
  `elasticsearch.roles: []` so that the subchart sets no `cluster.initial_master_nodes`): keep `elasticsearch.replicas`
  to 1.

The indices of an existing volume are kept: enabling the security of an existing node is supported. Until the
`elasticsearch-setup` Job has run at the end of the upgrade, the Databox API and workers get a 401 from Elasticsearch.
The `elastic` password is only read from `elasticsearch.secret.password` as long as it has not been changed in
Elasticsearch (`_security/user/elastic/_password` API or `elasticsearch-reset-password`). After such a change, a new
value of `elasticsearch.secret.password` is ignored, even after a restart: change the password in Elasticsearch and set
the same value in `elasticsearch.secret.password`, otherwise the readiness probe and the `elasticsearch-setup` Job get a
401.

With an external cluster (`elasticsearch.enabled: false`), nothing is created: set `elasticsearch.username` and
`elasticsearch.password` to an existing user, or empty both for a cluster without authentication.

### PostgreSQL 18

The applications declare PostgreSQL 18 to Doctrine and run on PostgreSQL 12 or later. An external PostgreSQL
(`postgresql.enabled: false`) must be 12 at least, 18 is recommended.

The default `postgresql.image` is now `postgres:18.7-alpine`. This image keeps its data in
`/var/lib/postgresql/18/docker`: the chart mounts the `postgresql.persistence.subPath` directory of its volume on
`/var/lib/postgresql` (formerly on `/var/lib/postgresql/data`) and no longer sets `PGDATA`. `postgresql.image` must be
an official image of PostgreSQL 18 or later.

### RabbitMQ 3.7 → 4.3

The default `rabbitmq.image` is now `rabbitmq:4.3.9-management`. The applications and the configurator work with it
as they are (durable queues only, no global prefetch, no `rabbitmq.conf` key removed by 4.x), with one change of
behaviour: RabbitMQ 4.3 no longer applies the delivery timeouts to classic queues, see
[RabbitMQ delivery timeouts](#rabbitmq-delivery-timeouts).

RabbitMQ 4.3 only starts on the data of a 4.2 node whose feature flags are all enabled, `khepri_db` included: on the
volume of an older version, its pod restarts in a loop. Since the queues only hold pending work, the simplest is to
start it on a new volume, with `rabbitmq.persistence.generation`:

1. With the stack closed to its users, let the workers empty every queue of every vhost, the `delay_*` queues (pending
   retries) included:

   ```bash
   for vhost in databox expose uploader s3events; do
     kubectl exec deploy/rabbitmq -- rabbitmqctl list_queues -p "$vhost" name messages messages_unacknowledged
   done
   ```

2. Upgrade the release with a new `rabbitmq.persistence.generation`, `rabbitmq.image` left to its default:

   ```yaml
   rabbitmq:
     persistence:
       generation: "4.3"
   ```

   - Helm creates the volume `phrasea-rabbitmq-4.3` (with the default `fullnameOverride`) and RabbitMQ 4.3 starts on
     it, then Helm deletes the former volume and the messages left in it. A PersistentVolume whose reclaim policy is
     `Retain` stays `Released`: delete it yourself.
   - The `pre-upgrade` run of the configurator leaves RabbitMQ alone and the `post-upgrade` one creates the vhosts,
     their permissions, the `s3events` exchange and queue and the policies: `stack.runMigrations` and
     `configurator.configure.rabbitmq` must stay enabled. The workers fail to connect until then, and restart.
   - Run this upgrade without `--wait` nor `--atomic`: Helm waits for the workloads before running the `post-upgrade`
     hook, while the workers only start once that hook has configured RabbitMQ.
   - `helm rollback` runs no configurator: it brings the former claim back as a new empty volume, that nothing
     configures. To go back, run a `helm upgrade` with the former values instead.

The next RabbitMQ upgrades that can not reuse the data of the running version go the same way, with another
generation. `rabbitmq.persistence.existingClaim` ignores the generation: point it to another, empty, claim instead.

To keep the messages instead, upgrade the node one minor version after the other, enabling all the feature flags
before the next one, with `kubectl set image` (a `helm upgrade` would run the configurator against a server it may
refuse, older than 3.12), then upgrade the release:

```bash
# for each image after the current one: 3.8.35, 3.9.29, 3.10.25, 3.11.28, 3.12.14, 3.13.7, 4.2.9, 4.3.9
# (all "-management"; 4.2 accepts the data of 3.13)
kubectl set image deploy/rabbitmq rabbitmq=rabbitmq:3.8.35-management
kubectl rollout status deploy/rabbitmq
kubectl exec deploy/rabbitmq -- rabbitmqctl enable_feature_flag all
# on 4.2.9, before 4.3.9
kubectl exec deploy/rabbitmq -- rabbitmqctl enable_feature_flag khepri_db
```

An external RabbitMQ (`rabbitmq.enabled: false`) must be 3.12 at least, 4.3 is recommended.
