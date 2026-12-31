{{/* Base name for every resource. */}}
{{- define "orderflow.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 50 | trimSuffix "-" -}}
{{- end -}}

{{/* Labels put on every resource. */}}
{{- define "orderflow.labels" -}}
{{ include "orderflow.selectorLabels" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{/*
Labels used by selectors. A Deployment's selector cannot be changed after it
is created, so these must stay stable.
*/}}
{{- define "orderflow.selectorLabels" -}}
app.kubernetes.io/name: {{ include "orderflow.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* The application image. Rendering fails if no tag is set. */}}
{{- define "orderflow.image" -}}
{{ .Values.image.repository }}:{{ required "image.tag is required" .Values.image.tag }}
{{- end -}}

{{/*
How the API and the worker reach Redis: through its Service name.
With a password, the URL refers to the REDIS_PASSWORD environment variable.
Kubernetes replaces $(REDIS_PASSWORD) when it starts the container, so the
password itself never appears in this chart or in the rendered manifests.
*/}}
{{- define "orderflow.redisUrl" -}}
{{- if .Values.redis.auth.existingSecret -}}
redis://:$(REDIS_PASSWORD)@{{ include "orderflow.name" . }}-redis:6379/0
{{- else -}}
redis://{{ include "orderflow.name" . }}-redis:6379/0
{{- end -}}
{{- end -}}

{{/* Environment variable that loads the Redis password from the Secret. */}}
{{- define "orderflow.redisPasswordEnv" -}}
- name: REDIS_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ .Values.redis.auth.existingSecret }}
      key: password
{{- end -}}

{{/* Pod-level security settings shared by the API and the worker. */}}
{{- define "orderflow.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 10001
runAsGroup: 10001
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{/* Container-level security settings shared by all containers. */}}
{{- define "orderflow.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop:
    - ALL
{{- end -}}

{{/*
Environment variables that switch tracing on in the API and the worker.
The resource attributes are put on every span. The namespace doubles as the
environment name, so traces from dev and prod can be told apart although
both run the same service names.
*/}}
{{- define "orderflow.tracingEnv" -}}
- name: OTEL_EXPORTER_OTLP_ENDPOINT
  value: {{ .Values.tracing.endpoint | quote }}
- name: OTEL_RESOURCE_ATTRIBUTES
  value: {{ printf "deployment.environment.name=%s,k8s.namespace.name=%s" .Release.Namespace .Release.Namespace | quote }}
{{- end -}}
