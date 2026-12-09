{{/*
Merge the per-environment overrides (the `superset:` block in
environments/who-afro-hcm.yaml) over the chart defaults, so templates can read
plain .Values.* keys.
*/}}
{{- define "superset.init" -}}
{{- $envOverrides := index .Values (default .Chart.Name .Values.name) -}}
{{- if $envOverrides -}}
{{- $_ := mustMergeOverwrite .Values $envOverrides -}}
{{- end -}}
{{- end -}}

{{/*
Shell snippet shared by every pod: the drivers installed by the init container
live outside site-packages, so PYTHONPATH has to pick them up first.
*/}}
{{- define "superset.pythonPath" -}}
export PYTHONPATH="/python-packages:/app/pythonpath:$PYTHONPATH"
{{- end -}}

{{/*
Init container that installs the extra DB drivers into the shared emptyDir.
*/}}
{{- define "superset.installDrivers" -}}
- name: install-drivers
  image: {{ .Values.image.repository }}:{{ .Values.image.tag }}
  imagePullPolicy: {{ .Values.image.pullPolicy }}
  command:
    - /bin/sh
    - -c
    - |
      set -e
      echo "Installing DB drivers: {{ join " " .Values.drivers }}"
      pip install --no-cache-dir --target=/python-packages {{ join " " .Values.drivers }}
      echo "Drivers installed."
  volumeMounts:
    - name: python-packages
      mountPath: /python-packages
  resources:
    {{- toYaml .Values.initContainers.resources | nindent 4 }}
{{- end -}}

{{/*
Lenspack (lenspack.enabled), ported from ng-central-prd: init container that
copies the plugin file from the Lenspack image (same image as the Lenspack
server) into the "lenspack" emptyDir.
*/}}
{{- define "superset.lenspackPlugin" -}}
- name: copy-lenspack-plugin
  image: "{{ .Values.lenspack.image.repository }}:{{ .Values.lenspack.pluginTag | default .Values.lenspack.image.tag }}"
  imagePullPolicy: {{ .Values.lenspack.image.pullPolicy }}
  command: ["cp", "/app/packages/hosts/superset/plugin/lenspack_superset.py", "/app/lenspack/"]
  volumeMounts:
    - name: lenspack
      mountPath: /app/lenspack
  resources:
    {{- toYaml .Values.lenspack.resources | nindent 4 }}
{{- end -}}

{{/*
Lenspack plugin settings, read by the plugin from the environment.
*/}}
{{- define "superset.lenspackEnv" -}}
- name: LENSPACK_INTERNAL_URL
  value: {{ .Values.lenspack.internalUrl | quote }}
- name: LENSPACK_SERVICE_USER
  value: {{ .Values.lenspack.serviceUser | quote }}
- name: LENSPACK_CLICKHOUSE_LABEL_SUFFIX
  value: {{ .Values.lenspack.clickhouseLabelSuffix | quote }}
{{- end -}}

{{/*
Python run by the init job (lenspack.enabled): Lenspack's two roles (no
Superset permissions; Lenspack reads them by name) and its own login with the
Admin role, re-applied on every sync. LENSPACK_PASSWORD comes from the superset
Secret (envFrom); without 24+ characters the login is skipped with a WARNING.
*/}}
{{- define "superset.lenspackSetupScript" -}}
{{- if eq .Values.lenspack.serviceUser .Values.initJob.adminUsername }}{{ fail "lenspack.serviceUser must not be the admin login" }}{{ end -}}
import os

from superset.app import create_app
from werkzeug.security import check_password_hash

LENSPACK_USER = {{ .Values.lenspack.serviceUser | quote }}
ROLES = [r for r in ({{ .Values.lenspack.roles.user | quote }}, {{ .Values.lenspack.roles.admin | quote }}) if r]

app = create_app()
with app.app_context():
    from superset import db, security_manager as sm

    for name in ROLES:
        if sm.find_role(name) is None:
            sm.add_role(name)
            print(f"created role {name}")
    db.session.commit()

    # Admin, to save dashboards it doesn't own (each person's rights are checked per request)
    password = os.environ.get("LENSPACK_PASSWORD", "")
    if len(password) < 24:
        print(f"WARNING: the {{ .Values.secrets.name }} Secret has no LENSPACK_PASSWORD of at least 24 characters; "
              f"{LENSPACK_USER} login not created or updated")
    else:
        admin_role = sm.find_role("Admin")
        user = sm.find_user(username=LENSPACK_USER)
        if user is None:
            if not sm.add_user(LENSPACK_USER, "Lenspack", "Service", f"{LENSPACK_USER}@lenspack.invalid",
                               [admin_role], password):
                raise SystemExit(f"could not create user {LENSPACK_USER}")
            print(f"created user {LENSPACK_USER}")
        else:
            user.roles = [admin_role]
            user.active = True
            db.session.commit()
            if not check_password_hash(user.password, password):
                sm.reset_password(user.id, password)
                print(f"reset password of {LENSPACK_USER}")
    print("Lenspack setup done")
{{- end -}}

{{/*
Python run by the init job: the read-only viewer role (users.viewerRole) and
the fixed editor / viewer logins, ported from ng-central-prd's setup.py. Roles
and passwords (EDITOR_PASSWORD / VIEWER_PASSWORD from the superset Secret, via
envFrom) are re-applied on every sync; a login without its password is skipped.
*/}}
{{- define "superset.usersSetupScript" -}}
{{- $fixed := list .Values.initJob.adminUsername .Values.users.editor.username .Values.users.viewer.username }}
{{- if .Values.lenspack.enabled }}{{ $fixed = append $fixed .Values.lenspack.serviceUser }}{{ end }}
{{- if ne (len $fixed) (len (uniq $fixed)) }}{{ fail (printf "users: the admin, editor, viewer (and lenspack) logins must differ: %v" $fixed) }}{{ end -}}
{{- if has .Values.users.viewerRole (list "Admin" "Alpha" "Gamma" "sql_lab" "Public") }}{{ fail "users.viewerRole must not be a built-in role" }}{{ end -}}
import os

from superset.app import create_app
from werkzeug.security import check_password_hash

VIEWER_ROLE = {{ .Values.users.viewerRole | quote }}
CONNECTION = {{ if .Values.clickhouseDatabase.register }}{{ .Values.clickhouseDatabase.name | quote }}{{ else }}None{{ end }}
# username, email, roles, environment variable with the password
USERS = [
    ({{ .Values.users.editor.username | quote }}, {{ .Values.users.editor.email | quote }}, ["Alpha", "sql_lab"], "EDITOR_PASSWORD"),
    ({{ .Values.users.viewer.username | quote }}, {{ .Values.users.viewer.email | quote }}, [VIEWER_ROLE], "VIEWER_PASSWORD"),
]

# Gamma permissions the viewer role leaves out: they create or change charts, dashboards, tags, themes
EDIT_PERMISSIONS = {"can_add", "can_edit", "can_delete", "can_delete_embedded", "can_bulk_create", "can_tag",
                    "can_export_as_example"}
EDIT_VIEWS = {"Chart", "Dashboard", "Tag", "Theme"}     # can_write on these


def read_only(pvm):
    name, view = pvm.permission.name, pvm.view_menu.name
    return name not in EDIT_PERMISSIONS and not (name == "can_write" and view in EDIT_VIEWS)


app = create_app()
with app.app_context():
    from superset import db, security_manager as sm
    from superset.models.core import Database

    access = []
    if CONNECTION:
        database = db.session.query(Database).filter_by(database_name=CONNECTION).one_or_none()
        if database is None:
            print(f"WARNING: no database connection named {CONNECTION}; {VIEWER_ROLE} gets no database access")
        else:
            access = [sm.add_permission_view_menu("database_access", database.perm)]

    viewer_role = sm.find_role(VIEWER_ROLE) or sm.add_role(VIEWER_ROLE)
    viewer_role.permissions = [p for p in sm.find_role("Gamma").permissions if read_only(p)] + access
    db.session.commit()
    print(f"applied role {VIEWER_ROLE} ({len(viewer_role.permissions)} permissions)")

    for username, email, role_names, password_env in USERS:
        password = os.environ.get(password_env, "")
        if not password:
            print(f"WARNING: the {{ .Values.secrets.name }} Secret has no {password_env}; {username} login not created or updated")
            continue
        roles = [sm.find_role(name) for name in role_names]
        user = sm.find_user(username=username)
        if user is None:
            if not sm.add_user(username, username, "HCM", email, roles, password):
                raise SystemExit(f"could not create user {username}")
            print(f"created user {username}")
            continue
        user.roles = roles
        user.active = True
        db.session.commit()
        if not check_password_hash(user.password, password):
            sm.reset_password(user.id, password)
            print(f"reset password of {username}")
    print("Users setup done")
{{- end -}}
