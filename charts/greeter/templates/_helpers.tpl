{{- define "greeter.xdsTarget" -}}
xds:///{{ .Values.service.name }}.{{ .Release.Namespace }}.svc.cluster.local:{{ .Values.service.port }}
{{- end }}

{{- define "greeter.image" -}}
{{ .Values.image.repository }}:{{ required "image.tag must be set to an immutable tag (commit SHA)" .Values.image.tag }}
{{- end }}

{{/* Pod-level security context shared by server and client. */}}
{{- define "greeter.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 65532
runAsGroup: 65532
fsGroup: 65532
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{- define "greeter.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end }}

{{/* Init container that writes the Cloud Service Mesh xDS bootstrap file. */}}
{{- define "greeter.bootstrapInit" -}}
- name: grpc-td-init
  image: {{ .Values.mesh.bootstrapImage }}
  args:
    - --output=/tmp/bootstrap/td-grpc-bootstrap.json
    - --vpc-network-name={{ .Values.mesh.vpcNetworkName }}
    - --xds-server-uri={{ .Values.mesh.xdsServerUri }}
    - --generate-mesh-id
  resources:
    requests: { cpu: 10m, memory: 16Mi }
    limits: { memory: 64Mi }
  securityContext:
    {{- include "greeter.containerSecurityContext" . | nindent 4 }}
  volumeMounts:
    - name: grpc-td-conf
      mountPath: /tmp/bootstrap/
{{- end }}

{{/* xDS bootstrap location plus the CSM observability labels from Google's guide. */}}
{{- define "greeter.bootstrapEnv" -}}
- name: GRPC_XDS_BOOTSTRAP
  value: /tmp/grpc-xds/td-grpc-bootstrap.json
- name: POD_NAME
  valueFrom:
    fieldRef:
      fieldPath: metadata.name
- name: NAMESPACE_NAME
  valueFrom:
    fieldRef:
      fieldPath: metadata.namespace
- name: CONTAINER_NAME
  value: {{ .container }}
- name: CSM_WORKLOAD_NAME
  value: {{ .workload }}
- name: CSM_CANONICAL_SERVICE_NAME
  valueFrom:
    fieldRef:
      fieldPath: metadata.labels['service.istio.io/canonical-name']
- name: CSM_MESH_ID
  value: {{ .root.Values.mesh.meshId }}
- name: OTEL_RESOURCE_ATTRIBUTES
  value: k8s.pod.name=$(POD_NAME),k8s.namespace.name=$(NAMESPACE_NAME),k8s.container.name=$(CONTAINER_NAME)
{{- end }}

{{- define "greeter.bootstrapMount" -}}
- name: grpc-td-conf
  mountPath: /tmp/grpc-xds/
  readOnly: true
{{- end }}

{{- define "greeter.bootstrapVolume" -}}
- name: grpc-td-conf
  emptyDir:
    medium: Memory
{{- end }}
