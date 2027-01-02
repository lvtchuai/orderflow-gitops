{{/*
The API pod template. The Deployment and the Rollout both include it, so the
pods are the same whichever of the two runs them.
*/}}
{{- define "orderflow.apiPodTemplate" -}}
metadata:
  labels:
    {{- include "orderflow.selectorLabels" . | nindent 4 }}
    app.kubernetes.io/component: api
    app.kubernetes.io/version: {{ .Values.image.tag | trunc 63 | quote }}
spec:
  securityContext:
    {{- include "orderflow.podSecurityContext" . | nindent 4 }}
  containers:
    - name: api
      image: {{ include "orderflow.image" . }}
      imagePullPolicy: IfNotPresent
      ports:
        - name: http
          containerPort: 8000
      env:
        {{- if .Values.redis.auth.existingSecret }}
        # Must come before REDIS_URL, which refers to it.
        {{- include "orderflow.redisPasswordEnv" . | nindent 8 }}
        {{- end }}
        - name: REDIS_URL
          value: {{ include "orderflow.redisUrl" . | quote }}
        - name: ERROR_RATE
          value: {{ .Values.api.errorRate | quote }}
        - name: LATENCY_MS
          value: {{ .Values.api.latencyMs | quote }}
        - name: ORDER_TTL_SECONDS
          value: {{ .Values.api.orderTtlSeconds | quote }}
        {{- if .Values.tracing.endpoint }}
        {{- include "orderflow.tracingEnv" . | nindent 8 }}
        {{- end }}
        {{- if .Values.api.rollout.enabled }}
        # The Downward API: Kubernetes passes the pod one of its own labels.
        # Argo Rollouts gives the old and the new version different values,
        # so the API can say in each answer which of the two gave it.
        - name: APP_REVISION
          valueFrom:
            fieldRef:
              fieldPath: metadata.labels['rollouts-pod-template-hash']
        {{- end }}
      # Liveness: is the process alive? Failing it restarts the container.
      # /healthz does not check Redis, so a Redis outage does not restart
      # every API pod.
      livenessProbe:
        httpGet:
          path: /healthz
          port: http
        periodSeconds: 10
        timeoutSeconds: 2
        failureThreshold: 3
      # Readiness: can this pod serve traffic? Failing it removes the pod
      # from the Service without restarting it. /readyz pings Redis.
      readinessProbe:
        httpGet:
          path: /readyz
          port: http
        periodSeconds: 5
        timeoutSeconds: 3
        failureThreshold: 2
      {{- if .Values.api.shutdownDelaySeconds }}
      # When a pod is being removed, Kubernetes tells the Service to stop
      # sending it requests and tells the container to stop, both at once.
      # Requests already on their way can arrive after the process has quit.
      # Sleeping first keeps the pod serving until the Service has caught up.
      lifecycle:
        preStop:
          sleep:
            seconds: {{ .Values.api.shutdownDelaySeconds }}
      {{- end }}
      resources:
        {{- toYaml .Values.api.resources | nindent 8 }}
      securityContext:
        {{- include "orderflow.containerSecurityContext" . | nindent 8 }}
{{- end -}}
