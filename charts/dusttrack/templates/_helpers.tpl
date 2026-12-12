{{/* Labels on every object (metadata only: selectors and pod templates are never changed by them). */}}
{{- define "dusttrack.labels" -}}
app.kubernetes.io/part-of: dusttrack
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{/* ECR image of one service: (list . "frontend") -> <registry>/dusttrack-frontend:<tag> */}}
{{- define "dusttrack.image" -}}
{{- $root := index . 0 -}}
{{- $name := index . 1 -}}
{{- $v := $root.Values -}}
{{- $registry := $v.image.registry | default (printf "%s.dkr.ecr.%s.amazonaws.com" (required "aws.accountId is required" $v.aws.accountId) (required "aws.region is required" $v.aws.region)) -}}
{{- printf "%s/dusttrack-%s:%s" $registry $name (required "image.tag is required (sha-<commit>)" $v.image.tag) -}}
{{- end -}}

{{- define "dusttrack.changeCause" -}}
{{- .Values.changeCause | default (printf "deploy %s" .Values.image.tag) -}}
{{- end -}}
