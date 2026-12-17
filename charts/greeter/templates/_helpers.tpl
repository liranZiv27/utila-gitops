{{- define "greeter.xdsTarget" -}}
xds:///{{ .Values.service.name }}.{{ .Release.Namespace }}.svc.cluster.local:{{ .Values.service.port }}
{{- end }}

{{- define "greeter.image" -}}
{{ .Values.image.repository }}:{{ .Values.image.tag }}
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

{{- define "greeter.bootstrapEnv" -}}
- name: GRPC_XDS_BOOTSTRAP
  value: /tmp/grpc-xds/td-grpc-bootstrap.json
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
