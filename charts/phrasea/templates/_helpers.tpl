{{/*
Check if resourceQuota is enabled for a component.
Uses component-level value if defined, otherwise falls back to global value.
Usage: {{ include "ps.resourceQuota" (dict "local" .resourceQuota "global" $.Values.resourceQuota) }}
*/}}
{{- define "ps.resourceQuota" -}}
{{- if not (kindIs "invalid" .local) -}}
{{- .local -}}
{{- else -}}
{{- .global | default false -}}
{{- end -}}
{{- end -}}

{{- define "ps.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default "ps" .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "ps.name" -}}
{{- .Values.nameOverride | default "ps" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Labels that select the pods of the chart by release, network role and application, added to
the pod template labels only: a Deployment or StatefulSet selector is immutable, changing it
would break the upgrade of an existing release.
role: php, nginx, client, indexer, job, or the name of the component (keycloak, redis...).
app: the application (databox, expose, uploader) the pod belongs to, if any.
Usage: {{ include "phrasea.podLabels" (dict "ctx" $ "role" "php" "app" $appName) | nindent 8 }}
*/}}
{{- define "phrasea.podLabels" -}}
app.kubernetes.io/instance: {{ .ctx.Release.Name | quote }}
app.kubernetes.io/part-of: phrasea
phrasea.alchemy.fr/role: {{ required "Missing role of phrasea.podLabels" .role | quote }}
{{- with .app }}
phrasea.alchemy.fr/app: {{ . | quote }}
{{- end }}
{{- end -}}

{{/*
NetworkPolicyPeer list (one peer) built from the namespaceSelector and/or podSelector of a value: both
in the same peer, so a pod must match both. An empty selector ({}) is kept: it matches every namespace
or pod, whereas a missing namespaceSelector restricts the peer to the namespace of the release.
Usage: {{ include "phrasea.np.selectorPeer" (dict "selectors" $.Values.networkPolicy.dns "name" "networkPolicy.dns") }}
*/}}
{{- define "phrasea.np.selectorPeer" -}}
{{- $peer := dict -}}
{{- range $key := list "namespaceSelector" "podSelector" -}}
{{- $selector := index ($.selectors | default dict) $key -}}
{{- if not (kindIs "invalid" $selector) -}}
{{- $_ := set $peer $key $selector -}}
{{- end -}}
{{- end -}}
{{- if not $peer -}}
{{- fail (printf "%s needs a namespaceSelector and/or a podSelector" .name) -}}
{{- end -}}
{{- list $peer | toYaml -}}
{{- end -}}

{{/*
NetworkPolicyPeer list of the ingress controller pods (networkPolicy.ingressController).
*/}}
{{- define "phrasea.np.ingressControllerPeer" -}}
{{- include "phrasea.np.selectorPeer" (dict "selectors" .Values.networkPolicy.ingressController "name" "networkPolicy.ingressController") -}}
{{- end -}}

{{/*
NetworkPolicyPeer list of the pods of the release with a role (phrasea.podLabels), optionally of one
application and/or one tier.
Usage: {{ include "phrasea.np.rolePeer" (dict "ctx" $ "role" "php" "app" "databox") | nindent 4 }}
*/}}
{{- define "phrasea.np.rolePeer" -}}
- podSelector:
    matchLabels:
      app.kubernetes.io/instance: {{ .ctx.Release.Name | quote }}
      phrasea.alchemy.fr/role: {{ required "Missing role of phrasea.np.rolePeer" .role | quote }}
      {{- with .app }}
      phrasea.alchemy.fr/app: {{ . | quote }}
      {{- end }}
      {{- with .tier }}
      tier: {{ . | quote }}
      {{- end }}
{{- end -}}

{{/*
NetworkPolicyPeers of the pods of the enabled dependency charts (parade): they reach Keycloak
(KEYCLOAK_INTERNAL_URL of their bootstrap Job), PostgreSQL (their database in the bundled instance)
and Mailpit (SMTP) in the cluster.
Their app.kubernetes.io/name label is the alias of the dependency (the Chart.Name seen by the sub-chart), unless its
nameOverride is set.
Usage: include "phrasea.np.dependencyPeers" $
*/}}
{{- define "phrasea.np.dependencyPeers" -}}
{{- range $app := list "parade" }}
{{- with index $.Values $app }}
{{- if .enabled }}
- podSelector:
    matchLabels:
      app.kubernetes.io/instance: {{ $.Release.Name | quote }}
      app.kubernetes.io/name: {{ .nameOverride | default $app | trunc 63 | trimSuffix "-" | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
spec.podSelector of a NetworkPolicy: the pods of one tier of the release.
Usage: {{ include "phrasea.np.podSelector" (dict "ctx" $ "tier" "keycloak") | nindent 2 }}
*/}}
{{- define "phrasea.np.podSelector" -}}
podSelector:
  matchLabels:
    app.kubernetes.io/instance: {{ .ctx.Release.Name | quote }}
    tier: {{ .tier | quote }}
{{- end -}}

{{/*
Egress rule to the cluster DNS (networkPolicy.dns), UDP and TCP.
*/}}
{{- define "phrasea.np.dnsEgress" -}}
- to:
    {{- include "phrasea.np.selectorPeer" (dict "selectors" .Values.networkPolicy.dns "name" "networkPolicy.dns") | nindent 4 }}
  ports:
    - protocol: UDP
      port: 53
    - protocol: TCP
      port: 53
{{- end -}}

{{/*
spec.policyTypes of the NetworkPolicy of a data store: its ingress, and its egress too when
networkPolicy.restrictDataStoresEgress is set (its egress rules then follow).
*/}}
{{- define "phrasea.np.dataStorePolicyTypes" -}}
policyTypes:
  - Ingress
  {{- if .Values.networkPolicy.restrictDataStoresEgress }}
  - Egress
  {{- end }}
{{- end -}}

{{/*
elasticsearch.uname of the Elasticsearch sub-chart: the "app" label of its pods and the prefix of its
resource names (<uname>-credentials...).
*/}}
{{- define "phrasea.elasticsearch.uname" -}}
{{- with .Values.elasticsearch -}}
{{- if .fullnameOverride -}}
{{- .fullnameOverride -}}
{{- else -}}
{{- printf "%s-%s" (.nameOverride | default .clusterName) .nodeGroup -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
"true" when the bundled Elasticsearch already runs with its security enabled and is ready: its readiness probe
authenticates as "elastic", so the elasticsearch-setup Job can reach it before the upgrade.
Reads the running StatefulSet (lookup): always empty with helm template or --dry-run.
*/}}
{{- define "elasticsearch.securedAndReady" -}}
{{- with lookup "apps/v1" "StatefulSet" .Release.Namespace (include "phrasea.elasticsearch.uname" .) }}
{{- $secured := false }}
{{- range (index .spec.template.spec.containers 0).env }}
{{- if and (eq .name "xpack.security.enabled") (eq (toString .value) "true") }}
{{- $secured = true }}
{{- end }}
{{- end }}
{{- if and $secured (gt (int (dig "status" "readyReplicas" 0 .)) 0) -}}
true
{{- end }}
{{- end }}
{{- end }}

{{/*
Quoted image of a Phrasea component: "<repository.baseUrl>/<name>:<repository.tag>".
Quoted so that the manifest stays valid YAML when repository.tag is empty: helm lint ignores the fail of
app-version-check.yaml and renders the other templates with an empty tag, where an unquoted "image: <base>/<name>:"
cannot be parsed. A tool that lints the chart before all of its values are known (repository.tag included) can then
lint it; the rendering of the release still fails on the missing version.
Usage: {{ include "phrasea.image" (dict "root" $ "name" "ps-dashboard") }}
*/}}
{{- define "phrasea.image" -}}
{{- printf "%s/%s:%s" .root.Values.repository.baseUrl .name (.root.Values.repository.tag | default "" | toString) | quote -}}
{{- end }}

{{/*
Pull secrets of the Phrasea pods: the static image.pullSecret and/or the
private ECR Secret kept up to date by the ecrTokenRefresher CronJob.
*/}}
{{- define "imagePullSecrets" }}
{{- if or .Values.image.pullSecret.enabled .Values.ecrTokenRefresher.enabled }}
imagePullSecrets:
{{- if .Values.image.pullSecret.enabled }}
- name: {{ .Values.image.pullSecret.name }}
{{- end }}
{{- if .Values.ecrTokenRefresher.enabled }}
- name: {{ .Values.ecrTokenRefresher.secretName }}
{{- end }}
{{- end }}
{{- end }}

{{- define "secretName.rabbitmq" -}}
{{- .Values.rabbitmq.externalSecretName | default "rabbitmq-secret" -}}
{{- end }}

{{/*
PersistentVolumeClaim of the embedded RabbitMQ: rabbitmq.persistence.existingClaim, or the one of the chart, suffixed
with rabbitmq.persistence.generation when set. Empty without persistence.
The generation must be a string: a number does not keep the form it was written in (4.10 is read as 4.1, 20261223 is
printed 2.0261223e+07), which would name another volume than the expected one.
*/}}
{{- define "rabbitmq.claimName" -}}
{{- with .Values.rabbitmq.persistence }}
{{- if .enabled }}
{{- if .existingClaim }}
{{- .existingClaim }}
{{- else }}
{{- $generation := "" }}
{{- if not (kindIs "invalid" .generation) }}
{{- if not (typeIs "string" .generation) }}
{{- fail (printf "rabbitmq.persistence.generation is not a string (read as %v): quote it in a values file (generation: \"4.3\"), use --set-string on the command line" .generation) }}
{{- end }}
{{- $generation = .generation }}
{{- end }}
{{- if and $generation (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" $generation)) }}
{{- fail (printf "rabbitmq.persistence.generation %q: lowercase letters, digits, \"-\" and \".\" only, each part between two dots starting and ending with a letter or a digit" $generation) }}
{{- end }}
{{- $claim := printf "%s-rabbitmq%s" (include "ps.fullname" $) (ternary (printf "-%s" $generation) "" (ne $generation "")) }}
{{- if gt (len $claim) 253 }}
{{- fail (printf "rabbitmq.persistence.generation %q: the volume name %q is longer than 253 characters" $generation $claim) }}
{{- end }}
{{- $claim }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{/*
"true" when the upgrade starts the embedded RabbitMQ on another volume than the running one: another claim
(rabbitmq.persistence.generation, existingClaim or persistence changed), or another image without persistence.
The pre-upgrade run of the configurator then leaves RabbitMQ alone: the RabbitMQ in place is about to be replaced by an
empty one, and may be a version the configurator refuses. Its post-upgrade run configures the new one.
Reads the running Deployment (lookup): always empty with helm template or --dry-run.
*/}}
{{- define "rabbitmq.volumeRenewed" -}}
{{- if .Values.rabbitmq.enabled }}
{{- with lookup "apps/v1" "Deployment" .Release.Namespace "rabbitmq" }}
{{- $liveClaim := "" }}
{{- range .spec.template.spec.volumes }}
{{- if and (eq .name "data") .persistentVolumeClaim }}
{{- $liveClaim = .persistentVolumeClaim.claimName }}
{{- end }}
{{- end }}
{{- $claim := include "rabbitmq.claimName" $ }}
{{- $liveImage := (index .spec.template.spec.containers 0).image }}
{{- if or (ne $liveClaim $claim) (and (not $claim) (ne $liveImage $.Values.rabbitmq.image)) -}}
true
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- define "secretName.postgresql" -}}
{{- .Values.postgresql.externalSecretName | default "postgresql-secret" -}}
{{- end }}
{{- define "secretName.sockudo" -}}
{{- .Values.sockudo.externalSecretName | default "sockudo" -}}
{{- end }}
{{- define "secretName.elasticsearch" -}}
{{- .Values.elasticsearch.externalSecretName | default "databox-elasticsearch" -}}
{{- end }}
{{- define "secretName.mailer" -}}
{{- .Values.mailer.externalSecretName | default "mailer" -}}
{{- end }}

{{- define "secretRef.ingress.tls.wildcard" -}}
{{- with .Values.ingress.tls.wildcard }}
{{- if and .enabled .externalSecretName -}}
{{- .externalSecretName -}}
{{- else if $.Values.acme.enabled -}}
{{- printf "%s-wildcard-tls" (include "ps.fullname" $) -}}
{{- else -}}
gateway-tls
{{- end }}
{{- end }}
{{- end }}

{{/*
Sockudo server side endpoint for PHP services (overrides the public SOCKUDO_HOST of the sockudo/urls-config ConfigMaps).
Included by envRef.phpApp, so every PHP pod gets it.
*/}}
{{- define "envRef.sockudo" }}
{{- if and .Values.sockudo.enabled .Values.sockudo.serverSide.internal }}
- name: SOCKUDO_HOST
  value: {{ .Values.sockudo.serverSide.host | quote }}
- name: SOCKUDO_PORT
  value: {{ .Values.sockudo.serverSide.port | quote }}
- name: SOCKUDO_SCHEME
  value: {{ .Values.sockudo.serverSide.scheme | quote }}
{{- end }}
{{- end }}

{{- define "envFrom.rabbitmq" }}
- configMapRef:
    name: rabbitmq-php-config
- secretRef:
    name: {{ include "secretName.rabbitmq" . }}
{{- end }}

{{- define "envFrom.postgresql" }}
- configMapRef:
    name: postgresql-php-config
- secretRef:
    name: {{ include "secretName.postgresql" . }}
{{- end }}

{{- define "envFrom.phpApp.base" }}
- configMapRef:
    name: php-config
- configMapRef:
    name: urls-config
- configMapRef:
    name: configurator-s3
{{- end }}
{{- define "envFrom.phpApp" }}
{{- include "envFrom.phpApp.base" . }}
- configMapRef:
    name: mailer
- secretRef:
    name: {{ include "secretName.mailer" . }}
{{- end }}

{{/*
envFrom shared by the long running PHP services of an app (API, worker, scheduler).
Usage: {{ include "envFrom.phpService" (dict "app" $appName "ctx" . "glob" $ "worker" true) }}
*/}}
{{- define "envFrom.phpService" }}
{{- $appName := .app }}
{{- $ctx := .ctx }}
{{- $glob := .glob }}
{{- if $ctx.adminOAuthClient }}
- secretRef:
    name: {{ $ctx.adminOAuthClient.externalSecretName | default (printf "%s-admin-oauth-client-secret" $appName) }}
{{- end }}
{{- if eq "databox" $appName }}
- secretRef:
    name: {{ $appName }}-secrets
- secretRef:
    name: {{ include "secretName.elasticsearch" $glob }}
{{- if .worker }}
- secretRef:
    name: {{ $appName }}-worker-secrets
{{- end }}
- configMapRef:
    name: imagemagick-policies
{{- end }}
- configMapRef:
    name: {{ $appName }}-api-config
{{- if $glob.Values.sockudo.enabled }}
- configMapRef:
    name: sockudo
- secretRef:
    name: {{ include "secretName.sockudo" $glob }}
{{- end }}
{{- if $glob.Values.matomo.enabled }}
- configMapRef:
    name: matomo
- secretRef:
    name: matomo
{{- end }}
{{- end }}

{{- define "envRef.phpApp" }}
{{- $appName := .app }}
{{- $ctx := .ctx }}
{{- $glob := .glob }}
{{- if $ctx.api }}
{{- if $ctx.api.config }}
{{- if $ctx.api.config.s3Storage }}
{{- $secretName := $ctx.api.config.s3Storage.externalSecretKey | default (printf "%s-s3-secret" $appName) }}
{{- $mapping := $ctx.api.config.s3Storage.externalSecretMapping }}
- name: S3_ACCESS_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $secretName }}
      key: {{ $mapping.accessKey }}
- name: S3_SECRET_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $secretName }}
      key: {{ $mapping.secretKey }}
{{- end }}
{{- end }}
{{- end }}
{{- if $ctx.enabled }}
- name: APP_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ $ctx.appSecret.externalSecretName | default (printf "%s-app-secret" $appName) }}
      key: APP_SECRET
{{- end }}
{{- if $ctx.rabbitmq }}
- name: RABBITMQ_VHOST
  value: {{ $ctx.rabbitmq.vhost | quote }}
{{- end }}
- name: CONFIGURATOR_DB_NAME
  value: {{ $glob.Values.configurator.database.name | quote }}
{{- if $ctx.database }}
- name: DB_NAME
  value: {{ $ctx.database.name | quote }}
{{- end }}
{{- include "envRef.sockudo" $glob }}
{{- end }}

{{- define "app.s3Storage.configMap" }}
{{- $ctx := .ctx }}
{{- $glob := .glob }}
{{- $appName := .app }}
{{- $appConfig := index $glob.Values $appName }}
S3_ENDPOINT: {{ tpl $ctx.s3Storage.endpoint $glob | quote }}
S3_REGION: {{ required (printf "Missing %s.api.config.s3Storage.region" $appName) $ctx.s3Storage.region | quote }}
S3_USE_PATH_STYLE_ENDPOINT: {{ or $ctx.s3Storage.usePathStyleEndpoint $glob.Values.minio.enabled | quote }}
S3_BUCKET_NAME: {{ $ctx.s3Storage.bucketName | quote }}
S3_PATH_PREFIX: {{ $ctx.s3Storage.pathPrefix | quote }}
S3_MULTIPART_MIN_CHUNK_SIZE: {{ $appConfig.s3MultipartMinChunkSize | quote }}
S3_MULTIPART_MAX_CHUNK_SIZE: {{ $appConfig.s3MultipartMaxChunkSize | quote }}
S3_MULTIPART_MAX_PART_NUMBER: {{ $appConfig.s3MultipartMaxPartNumber | quote }}
S3_MAX_OBJECT_SIZE: {{ $appConfig.s3MaxObjectSize | quote }}
MULTIPART_UPLOAD_RATE_LIMIT: {{ $appConfig.multipartUploadRateLimit | quote }}
MULTIPART_UPLOAD_MAX_PENDING: {{ $appConfig.multipartUploadMaxPending | quote }}
{{- end }}

{{- define "app.cloudFront.configMap" }}
{{- $appName := .app }}
{{- $ctx := .ctx }}
{{- $glob := .glob }}
{{- if $ctx.cloudFront.url }}
CLOUD_FRONT_URL: {{ tpl $ctx.cloudFront.url $glob | quote }}
CLOUD_FRONT_REGION: {{ required (printf "Missing %s.api.config.cloudFront.region" $appName) $ctx.cloudFront.region | quote }}
CLOUD_FRONT_PRIVATE_KEY: {{ $ctx.cloudFront.privateKey | quote }}
CLOUD_FRONT_KEY_PAIR_ID: {{ $ctx.cloudFront.keyPairId | quote }}
CLOUD_FRONT_TTL: {{ $ctx.cloudFront.ttl | quote }}
{{- end }}
{{- end }}

{{- define "app.client.configMap" }}
{{- $ctx := .ctx }}
{{- $glob := .glob }}
DEV_MODE: "0"
CLIENT_ID: {{ $ctx.client.oauthClient.id | quote }}
{{- if $glob.Values.keycloak.autoConnectIdP }}
AUTO_CONNECT_IDP: {{ $glob.Values.keycloak.autoConnectIdP | quote }}
{{- end }}
{{- $sentry := $glob.Values.sentry | default dict }}
{{- $sentryFrontend := get $sentry "frontend" | default dict }}
{{- $sentryFrontendEnabled := index $sentryFrontend "enabled" }}
{{- if eq $sentryFrontendEnabled nil }}
{{- $sentryFrontendEnabled = (get $sentry "enabled" | default false) }}
{{- end }}
{{- $sentryFrontendDsn := index $sentryFrontend "clientDsn" }}
{{- if eq $sentryFrontendDsn nil }}
{{- $sentryFrontendDsn = (get $sentry "clientDsn") }}
{{- end }}
{{- if $sentryFrontendEnabled }}
SENTRY_DSN: {{ required "Missing sentry frontend DSN (sentry.frontend.clientDsn or sentry.clientDsn)" $sentryFrontendDsn | quote }}
SENTRY_ENVIRONMENT: {{ required "Missing sentry environment (sentry.environment)" (get $sentry "environment") | quote }}
SENTRY_TUNNEL_RATE_LIMIT_PER_IP: {{ get $sentryFrontend "tunnelRateLimitPerIp" | quote }}
SENTRY_TUNNEL_RATE_LIMIT_GLOBAL: {{ get $sentryFrontend "tunnelRateLimitGlobal" | quote }}
{{- end }}
{{- if $glob.Values.matomo.enabled }}
MATOMO_URL: {{ required "Missing matomo.baseUrl" $glob.Values.matomo.baseUrl | quote }}
MATOMO_SITE_ID: {{ required "Missing matomo.siteId" $glob.Values.matomo.siteId | quote }}
MATOMO_MEDIA_PLUGIN_ENABLED: {{ $glob.Values.matomo.mediaPluginEnabled | quote }}
MATOMO_DISABLE_COOKIES: {{ $glob.Values.matomo.disableCookies | ternary "1" "0" | quote }}
MATOMO_COOKIE_CONSENT: {{ $glob.Values.matomo.cookieConsent | ternary "1" "0" | quote }}
{{- end }}
ALLOW_INDEXING: {{ $ctx.client.allowIndexing | quote }}
CSP_REPORT_ONLY: {{ $glob.Values.security.csp.reportOnly | quote }}
CSP_EXTRA_SOURCES: {{ $glob.Values.security.csp.extraSources | quote }}
{{- if $ctx.client }}
{{- if $ctx.client.csp }}
ALLOWED_FRAME_ANCESTORS: {{ $ctx.client.csp.allowedFrameAncestors | quote }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Allowed file types of an app: its own allowedFileTypes, else the shared storage.allowedFileTypes.
Usage: {{ include "app.allowedFileTypes" (dict "app" $.Values.databox "glob" $) }}
*/}}
{{- define "app.allowedFileTypes" -}}
{{- .app.allowedFileTypes | default .glob.Values.storage.allowedFileTypes -}}
{{- end -}}

{{- define "ingress.apiVersion" -}}
{{- if .Capabilities.APIVersions.Has "networking.k8s.io/v1/Ingress" -}}
networking.k8s.io/v1
{{- else -}}
networking.k8s.io/v1beta1
{{- end -}}
{{- end -}}

{{/*
Effective IP allowlist of an Ingress, comma separated: ingress.ipAllowlist + <ingress>.ipAllowlist.extra.
Empty (no restriction) when both are empty or when <ingress>.ipAllowlist.enabled is false.
Usage: include "ingress.ipAllowlist" (dict "_" $ "ingress" .ingress)
*/}}
{{- define "ingress.ipAllowlist" -}}
{{- $cfg := .ingress.ipAllowlist | default dict -}}
{{- if or (not (hasKey $cfg "enabled")) $cfg.enabled -}}
{{- concat (._.Values.ingress.ipAllowlist | default list) ($cfg.extra | default list) | uniq | join "," -}}
{{- end -}}
{{- end -}}

{{/*
security.adminAllowedSourceRanges as a list of CIDRs, empty when unset.
Usage: include "security.adminAllowedSourceRanges" $ | fromJsonArray
*/}}
{{- define "security.adminAllowedSourceRanges" -}}
{{- $ranges := list -}}
{{- range splitList "," (.Values.security.adminAllowedSourceRanges | default "") -}}
{{- with trim . -}}
{{- $ranges = append $ranges . -}}
{{- end -}}
{{- end -}}
{{- toJson $ranges -}}
{{- end -}}

{{/*
Annotations of an Ingress: the global ingress.annotations merged with the Ingress own
annotations, which take precedence, plus the IP allowlist and, for the Ingresses of an admin
console ("admin" true: MinIO console, Mailpit, Keycloak master realm), the
security.adminAllowedSourceRanges restriction:
- traefik: a single router.middlewares annotation chaining, in order, the
  admin-allowed-source-ranges Middleware, the IP allowlist Middleware, ingress.middlewares, the
  given middlewares and the router.middlewares annotation set in the values;
- other classes: for an admin console, the ingress-nginx allowlist-source-range annotation with
  the admin ranges, in place of any global allowlist (ingress-nginx takes a single one), unless
  the Ingress own annotations have an allowlist (allowlist-source-range or its
  whitelist-source-range alias); otherwise the whitelist-source-range annotation with the IP
  allowlist, unless the annotations already have it.
Usage: include "ingress.annotations" (dict "_" $ "name" "<ingress name>" "ingress" .ingress ["middlewares" (list ...)] ["admin" true])
*/}}
{{- define "ingress.annotations" -}}
{{- $root := ._ -}}
{{- $own := .ingress.annotations | default dict -}}
{{- $annotations := merge (deepCopy $own) (deepCopy ($root.Values.ingress.annotations | default dict)) -}}
{{- $allowlist := include "ingress.ipAllowlist" . -}}
{{- $adminRanges := list -}}
{{- if .admin -}}
  {{- $adminRanges = include "security.adminAllowedSourceRanges" $root | fromJsonArray -}}
{{- end -}}
{{- $restricted := $allowlist -}}
{{- if eq ($root.Values.ingress.className | default "") "traefik" -}}
  {{- $middlewares := list -}}
  {{- if $adminRanges -}}
    {{- $restricted = true -}}
    {{- $middlewares = append $middlewares (printf "%s-admin-allowed-source-ranges@kubernetescrd" $root.Release.Namespace) -}}
  {{- end -}}
  {{- if $allowlist -}}
    {{- $middlewares = append $middlewares (printf "%s-%s-ip-allowlist@kubernetescrd" $root.Release.Namespace .name) -}}
  {{- end -}}
  {{- $middlewares = concat $middlewares ($root.Values.ingress.middlewares | default list) (.middlewares | default list) -}}
  {{- with get $annotations "traefik.ingress.kubernetes.io/router.middlewares" -}}
    {{- $middlewares = append $middlewares . -}}
  {{- end -}}
  {{- if $middlewares -}}
    {{- $_ := set $annotations "traefik.ingress.kubernetes.io/router.middlewares" ($middlewares | uniq | join ",") -}}
  {{- end -}}
{{- else if and $adminRanges (not (or (hasKey $own "nginx.ingress.kubernetes.io/allowlist-source-range") (hasKey $own "nginx.ingress.kubernetes.io/whitelist-source-range"))) -}}
  {{- $restricted = true -}}
  {{- $_ := unset $annotations "nginx.ingress.kubernetes.io/whitelist-source-range" -}}
  {{- $_ := set $annotations "nginx.ingress.kubernetes.io/allowlist-source-range" (join "," $adminRanges) -}}
{{- else if and $allowlist (not (or (hasKey $annotations "nginx.ingress.kubernetes.io/allowlist-source-range") (hasKey $annotations "nginx.ingress.kubernetes.io/whitelist-source-range"))) -}}
  {{- $_ := set $annotations "nginx.ingress.kubernetes.io/whitelist-source-range" $allowlist -}}
{{- end -}}
{{- if $restricted -}}
  {{- /* HTTP-01 challenges must reach cert-manager unfiltered: its solver gets an Ingress of its own */ -}}
  {{- $_ := set $annotations "acme.cert-manager.io/http01-edit-in-place" "false" -}}
{{- end -}}
{{- with $annotations -}}
annotations:
{{ toYaml . | indent 2 }}
{{- end -}}
{{- end -}}

{{/*
Traefik Middleware restricting an Ingress to its IP allowlist (see "ingress.ipAllowlist"),
rendered as an extra YAML document. Nothing with another class or without restriction.
Usage: include "ingress.ipAllowlistMiddleware" (dict "_" $ "name" "<ingress name>" "ingress" .ingress)
*/}}
{{- define "ingress.ipAllowlistMiddleware" -}}
{{- $allowlist := include "ingress.ipAllowlist" . -}}
{{- if and $allowlist (eq (._.Values.ingress.className | default "") "traefik") }}
---
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: {{ .name }}-ip-allowlist
spec:
  ipAllowList:
    sourceRange:
    {{- range splitList "," $allowlist }}
      - {{ . | quote }}
    {{- end }}
{{- end }}
{{- end -}}

{{/*
spec.ingressClassName of an Ingress, omitted when ingress.className is empty
(the cluster default IngressClass then applies).
*/}}
{{- define "ingress.className" -}}
{{- with .Values.ingress.className -}}
ingressClassName: {{ . }}
{{- end -}}
{{- end -}}

{{- define "ingress.rule_path" }}
{{- if ._.Capabilities.APIVersions.Has "networking.k8s.io/v1/Ingress" }}
- backend:
    service:
      name: {{ .name }}
      port:
        number: {{ .port }}
  path: /
  pathType: Prefix
{{- else }}
- backend:
    serviceName: {{ .name }}
    servicePort: {{ .port }}
  path: {{ .path | default "/" }}
{{- end }}
{{- end }}

{{/*
Container of the configurator. A context holding a "skipRabbitmqConfigure" key (the root context merged into a dict)
disables the RabbitMQ configuration, whatever configurator.configure.rabbitmq.
Usage: {{ include "configurator.containerSpecs" $ }}
*/}}
{{- define "configurator.containerSpecs" -}}
name: configurator
image: {{ include "phrasea.image" (dict "root" . "name" "ps-configurator") }}
imagePullPolicy: {{ .Values.repository.imagePullPolicy }}
terminationMessagePolicy: FallbackToLogsOnError
env:
- name: PHRASEA_DOMAIN
  value: {{ .Values.stack.domain | quote }}
- name: VERIFY_SSL
  value: {{ .Values.security.verifySsl | quote }}
- name: VERIFY_HOST
  value: {{ .Values.security.verifyHost | quote }}
- name: AUTH_DB_NAME
  value: {{ .Values.auth.database.name | quote }}
{{- $configure := .Values.configurator.configure }}
{{- if hasKey . "skipRabbitmqConfigure" }}
{{- /* set on a copy: merge would take false for an empty value and keep the configured one */ -}}
{{- $configure = set (deepCopy $configure) "rabbitmq" false }}
{{- end }}
{{- range $key, $value := $configure }}
- name: CONFIGURATOR_CONFIGURE_{{ upper $key }}
  value: {{ $value | quote }}
{{- end }}
- name: CONFIGURATOR_DB_NAME
  value: {{ .Values.configurator.database.name | quote }}
- name: CONFIGURATOR_SERVICE_WAIT_TIMEOUT
  value: {{ .Values.configurator.serviceWaitTimeout | quote }}
- name: MIGRATE_WAIT_TIMEOUT
  value: {{ .Values.stack.migrations.waitTimeout | quote }}
{{- with .Values.configurator.presets }}
- name: CONFIGURATOR_PRESETS
  value: {{ . | quote }}
{{- end }}
- name: KEYCLOAK_ADMIN_PASSWORD_IS_DEFINITIVE
  value: {{ .Values.keycloak.defaultAdmin.passwordIsDefinitive | quote }}
- name: KC_REALM_HTML_DISPLAY_NAME
  value: {{ .Values.keycloak.realm.htmlDisplayName | quote }}
- name: KC_REALM_SUPPORTED_LOCALES
  value: {{ .Values.keycloak.realm.supportedLocales | quote }}
- name: KC_REALM_DEFAULT_LOCALE
  value: {{ .Values.keycloak.realm.defaultLocale | quote }}
- name: KC_REALM_LOGIN_REGISTRATION_ALLOWED
  value: {{ .Values.keycloak.realm.loginRegistrationAllowed | quote}}
- name: KC_REALM_LOGIN_RESET_PASSWORD_ALLOWED
  value: {{ .Values.keycloak.realm.loginResetPasswordAllowed | quote }}
- name: KC_REALM_LOGIN_REMEMBER_ME_ALLOWED
  value: {{ .Values.keycloak.realm.loginRememberMeAllowed | quote }}
- name: KC_REALM_LOGIN_WITH_EMAIL_ALLOWED
  value: {{ .Values.keycloak.realm.loginWithEmailAllowed | quote}}
- name: KC_REALM_LOGIN_VERIFY_EMAIL_ALLOWED
  value: {{ .Values.keycloak.realm.loginVerifyEmailAllowed | quote}}
- name: KC_REALM_LOGIN_EMAIL_AS_USERNAME
  value: {{ .Values.keycloak.realm.loginEmailAsUsername | quote }}
- name: KC_REALM_LOGIN_EDIT_USERNAME
  value: {{ .Values.keycloak.realm.loginEditUsername | quote }}
- name: KC_REALM_SSO_SESSION_IDLE_TIMEOUT
  value: {{ .Values.keycloak.realm.ssoSessionIdleTimeout | toString | quote }}
- name: KC_REALM_SSO_SESSION_MAX_LIFESPAN
  value: {{ .Values.keycloak.realm.ssoSessionMaxLifespan | toString | quote }}
- name: KC_REALM_CLIENT_SESSION_IDLE_TIMEOUT
  value: {{ .Values.keycloak.realm.clientSessionIdleTimeout | toString | quote }}
- name: KC_REALM_CLIENT_SESSION_MAX_LIFESPAN
  value: {{ .Values.keycloak.realm.clientSessionMaxLifespan | toString | quote }}
- name: KC_REALM_OFFLINE_SESSION_IDLE_TIMEOUT
  value: {{ .Values.keycloak.realm.offlineSessionIdleTimeout | toString | quote }}
- name: KC_REALM_OFFLINE_SESSION_MAX_LIFESPAN
  value: {{ .Values.keycloak.realm.offlineSessionMaxLifespan | toString | quote }}
- name: KC_REALM_USER_EVENT_ENABLED
  value: {{ .Values.keycloak.realm.userEventEnabled | quote }}
- name: KC_REALM_USER_EVENT_EXPIRATION
  value: {{ .Values.keycloak.realm.userEventExpiration | toString | quote }}
- name: KC_REALM_ADMIN_EVENT_ENABLED
  value: {{ .Values.keycloak.realm.adminEventEnabled | quote }}
- name: KC_REALM_ADMIN_EVENT_EXPIRATION
  value: {{ .Values.keycloak.realm.adminEventExpiration | toString | quote }}
- name: RABBITMQ_CONSOLE_URL
  value: {{ .Values.rabbitmq.consoleUrl | quote }}
- name: RABBITMQ_CONSUMER_TIMEOUTS
  value: {{ .Values.rabbitmq.consumerTimeouts | default "" | quote }}
- name: CONFIGURATOR_S3_BUCKET_NAME
  value: {{ .Values.configurator.s3.bucketName | quote }}
- name: S3_ENDPOINT
  value: {{ tpl .Values.configurator.s3.endpoint . | quote }}
{{- if .Values.minio.enabled }}
- name: S3_INTERNAL_URL
  value: {{ .Values.minio.internalBaseUrl | required "Missing minio.internalBaseUrl" | quote }}
{{- end }}
- name: S3_USE_PATH_STYLE_ENDPOINT
  value: {{ .Values.configurator.s3.usePathStyleEndpoint | quote }}
{{- $s3SecretName := .Values.configurator.s3.externalSecretKey | default "configurator-s3" }}
- name: S3_ACCESS_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $s3SecretName }}
      key: {{ .Values.configurator.s3.externalSecretMapping.accessKey }}
- name: S3_SECRET_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $s3SecretName }}
      key: {{ .Values.configurator.s3.externalSecretMapping.secretKey }}
- name: S3_REGION
  value: {{ required "Missing configurator.s3.region" .Values.configurator.s3.region | quote }}
- name: S3_PATH_PREFIX
  value: {{ .Values.configurator.s3.pathPrefix | default "" | quote }}
- name: REPORT_DB_NAME
  value: {{ .Values.report.databaseName | required "Missing report.databaseName" | quote }}
- name: KEYCLOAK_DB_NAME
  value: {{ .Values.keycloak.database.name | required "Missing keycloak.database.name" | quote }}
{{- range .Values._internal.services }}
{{- $appName := . }}
{{- with (index $.Values $appName) }}
- name: {{ upper $appName }}_DB_NAME
  value: {{ .database.name | quote }}
- name: {{ upper $appName }}_RABBITMQ_VHOST
  value: {{ .rabbitmq.vhost | quote }}
- name: {{ upper $appName }}_S3_BUCKET_NAME
  value: {{ .api.config.s3Storage.bucketName | quote }}
{{- if .adminOAuthClient }}
{{- $oauthSecretName := .adminOAuthClient.externalSecretName | default (printf "%s-admin-oauth-client-secret" $appName) }}
- name: {{ upper $appName }}_ADMIN_CLIENT_ID
  valueFrom:
    secretKeyRef:
      name: {{ $oauthSecretName }}
      key: ADMIN_CLIENT_ID
- name: {{ upper $appName }}_ADMIN_CLIENT_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ $oauthSecretName }}
      key: ADMIN_CLIENT_SECRET
{{- end }}
{{- end }}
{{- end }}
{{- with .Values.databox.exposeIntegration.clientId }}
- name: DATABOX_EXPOSE_INTEGRATION_CLIENT_ID
  value: {{ . | quote }}
{{- end }}
{{- with .Values.databox.desktopApp.clientId }}
- name: DATABOX_DESKTOP_CLIENT_ID
  value: {{ . | quote }}
{{- end }}
{{- with .Values.keycloak.defaultAdmin.email }}
- name: DEFAULT_ADMIN_EMAIL
  value: {{ . | quote }}
{{- end }}
{{- with .Values.databox.indexer.bucketName }}
- name: INDEXER_BUCKET_NAME
  value: {{ . | quote }}
{{- end }}
{{- with .Values.minio.notifyAmqpArn }}
- name: MINIO_NOTIFY_AMQP_ARN
  value: {{ . | quote }}
{{- end }}
{{- if .Values.databox.indexer.clientId }}
- name: INDEXER_DATABOX_CLIENT_ID
  value: {{ .Values.databox.indexer.clientId | quote }}
{{- end }}
{{- if .Values.databox.indexer.clientSecret }}
- name: INDEXER_DATABOX_CLIENT_SECRET
  value: {{ .Values.databox.indexer.clientSecret | quote }}
{{- end }}
{{- range .Values._internal.clients }}
{{- $appName := . }}
{{- with (index $.Values $appName) }}
- name: {{ upper $appName }}_CLIENT_ID
  value: {{ .client.oauthClient.id | quote }}
{{- end }}
{{- end }}
envFrom:
- secretRef:
    name: keycloak
{{- include "envFrom.phpApp" $ }}
{{- include "envFrom.rabbitmq" $ }}
{{- include "envFrom.postgresql" $ }}
{{- end }}

{{- define "envRef.configuratorSecrets" }}
{{- $secretName := .Values.configurator.s3.externalSecretKey | default "configurator-s3" }}
{{- $mapping := .Values.configurator.s3.externalSecretMapping }}
- name: CONFIGURATOR_S3_ACCESS_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $secretName }}
      key: {{ $mapping.accessKey }}
- name: CONFIGURATOR_S3_SECRET_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $secretName }}
      key: {{ $mapping.secretKey }}
{{- end }}

{{/*
Container of the migrate Job of a PHP app (bin/migrate.sh).
Usage: {{ include "migrate.appContainerSpecs" (dict "app" $appName "ctx" . "glob" $) }}
*/}}
{{- define "migrate.appContainerSpecs" -}}
{{- $appName := .app }}
{{- $ctx := .ctx }}
{{- $glob := .glob -}}
name: {{ $appName }}-php-job
image: {{ include "phrasea.image" (dict "root" $glob "name" (printf "ps-%s-api-php" $appName)) }}
imagePullPolicy: {{ $glob.Values.repository.imagePullPolicy }}
terminationMessagePolicy: FallbackToLogsOnError
env:
- name: PHP_MEMORY_LIMIT
  value: {{ $glob.Values.stack.migrations.phpMemoryLimit | quote }}
- name: MIGRATE_WAIT_TIMEOUT
  value: {{ $glob.Values.stack.migrations.waitTimeout | quote }}
{{- include "envRef.phpApp" . }}
{{- include "envRef.configuratorSecrets" $glob }}
envFrom:
{{- include "envFrom.phpApp" $glob }}
{{- include "envFrom.rabbitmq" $glob }}
{{- include "envFrom.postgresql" $glob }}
{{- if $ctx.adminOAuthClient }}
- secretRef:
    name: {{ $ctx.adminOAuthClient.externalSecretName | default (printf "%s-admin-oauth-client-secret" $appName) }}
{{- end }}
{{- if eq $appName "databox" }}
- secretRef:
    name: {{ include "secretName.elasticsearch" $glob }}
{{- end }}
- configMapRef:
    name: {{ $appName }}-api-config
{{- end }}

{{/*
Job installing or upgrading a component (bin/migrate.sh), as the Helm hooks of "hooks".
The script can be run again safely, so a failed Job is retried and the same Job serves several hooks.
"app" is set for the Jobs of an application only (phrasea.alchemy.fr/app label). "name" overrides the name of the Job,
<component>-migrate by default: its pods keep the tier <component>-migrate.
Usage: {{ include "migrate.job" (dict "glob" $ "component" "configurator" "hooks" (list "post-install" "pre-upgrade") "weight" 0 "container" (include "configurator.containerSpecs" $)) }}
*/}}
{{- define "migrate.job" -}}
{{- $glob := .glob -}}
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ .name | default (printf "%s-migrate" .component) }}
  annotations:
    "helm.sh/hook": {{ join "," .hooks }}
    "helm.sh/hook-weight": {{ .weight | toString | quote }}
    "helm.sh/hook-delete-policy": before-hook-creation,hook-succeeded
spec:
  template:
    metadata:
      labels:
        app: phrasea
        tier: {{ .component }}-migrate
        {{- include "phrasea.podLabels" (dict "ctx" $glob "role" "php" "app" .app) | nindent 8 }}
    spec:
      automountServiceAccountToken: false
      {{- include "imagePullSecrets" $glob | indent 6 }}
      {{- if $glob.Values.nodeSelector }}
      nodeSelector: {{ toYaml $glob.Values.nodeSelector | nindent 8 }}
      {{- end }}
      containers:
      - {{- .container | nindent 8 }}
        args: ["bin/migrate.sh"]
      restartPolicy: Never
  backoffLimit: 3
{{- end }}
