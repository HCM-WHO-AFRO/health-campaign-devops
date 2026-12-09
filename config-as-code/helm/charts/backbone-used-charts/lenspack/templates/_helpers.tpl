{{/*
Merge the per-environment overrides (the top-level `lenspack:` block in environments/who-afro-hcm.yaml) over the chart
defaults, so templates can read plain .Values.* keys. Same as the superset chart's superset.init; the superset chart reads
the same block (lenspack.enabled, image, pluginTag), so one switch and one tag drive both.
*/}}
{{- define "lenspack.init" -}}
{{- $envOverrides := index .Values (default .Chart.Name .Values.name) -}}
{{- if $envOverrides -}}
{{- $_ := mustMergeOverwrite .Values $envOverrides -}}
{{- end -}}
{{- end -}}

{{/*
Lenspack's superset.yaml: the config values, plus what the chart decides (port, path, state). With one pack, the
datasets come from lenspack.datasets (required). With several (config.packs), each pack lists its own datasets, and
Lenspack refuses a top-level list as well, so lenspack.datasets must be empty, and the top-level overlay keeps only panel.
*/}}
{{- define "lenspack.config" -}}
{{- $config := deepCopy (.Values.config | default dict) -}}
{{- $chart := dict "host" "0.0.0.0" "port" (int .Values.port) "publicPath" .Values.publicPath "state" "/data/superset-boards.json" "superset" (dict "url" .Values.supersetUrl "username" .Values.serviceUser) -}}
{{- if $config.packs -}}
{{- if .Values.datasets }}{{ fail "lenspack.datasets: with config.packs, list each pack's datasets under its packs entry, not here" }}{{ end -}}
{{- /* each pack has its own overlay; the top level keeps only panel (the chart's default overlay would stop the start) */ -}}
{{- $panel := (get ($config.overlay | default dict) "panel") -}}
{{- $_ := unset $config "overlay" -}}
{{- if $panel }}{{ $_ := set $config "overlay" (dict "panel" $panel) }}{{ end -}}
{{- else -}}
{{- $_ := set $chart "datasets" (required "lenspack.datasets: name the Superset datasets before enabling" (.Values.datasets | default nil)) -}}
{{- end -}}
{{- toYaml (mergeOverwrite $config $chart) -}}
{{- end }}
