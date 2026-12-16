#!/usr/bin/env bash

#
# Licensed to the Apache Software Foundation (ASF) under one or more
# contributor license agreements.  See the NOTICE file distributed with
# this work for additional information regarding copyright ownership.
# The ASF licenses this file to You under the Apache License, Version 2.0
# (the "License"); you may not use this file except in compliance with
# the License.  You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

. ./t/cli/common.sh

# check admin https enabled

git checkout conf/config.yaml

rm -f logs/admin-query-test.log
echo "
nginx_config:
    http:
        access_log: logs/admin-query-test.log
        access_log_buffer: 8192
deployment:
    admin:
        admin_listen:
            port: 9180
        https_admin: true
        admin_api_mtls:
            admin_ssl_cert: '../t/certs/apisix_admin_ssl.crt'
            admin_ssl_cert_key: '../t/certs/apisix_admin_ssl.key'
" > conf/config.yaml

make init

grep "listen 0.0.0.0:9180 ssl" conf/nginx.conf > /dev/null
if [ ! $? -eq 0 ]; then
    echo "failed: failed to enable https for admin"
    exit 1
fi

make run

admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
echo "admin key is " $admin_key
code=$(curl -v -k -i -m 20 -o /dev/null -s -w %{http_code} https://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: $admin_key")
if [ ! $code -eq 200 ]; then
    echo "failed: failed to enable https for admin"
    exit 1
fi

# A rejected query credential should leave an audit entry without the query string.
curl -ksS --max-time 10 -o /dev/null \
    'https://127.0.0.1:9180/apisix/admin/routes?api_key=admin-log-test-marker'
for _ in {1..10}; do
    grep -q ' 401 ' logs/admin-query-test.log && break
    sleep 1
done
if ! grep -Eq '"GET /apisix/admin/routes HTTP/[0-9.]+" 401 ' logs/admin-query-test.log ||
    grep -Fq 'admin-log-test-marker' logs/admin-query-test.log; then
    echo "failed: admin access log should record the request without its query"
    exit 1
fi

make stop

echo "passed: admin https enabled"

echo '
apisix:
  enable_admin: true
deployment:
  admin:
    admin_listen:
      ip: 127.0.0.2
      port: 9181
' > conf/config.yaml

make init

if ! grep "listen 127.0.0.2:9181;" conf/nginx.conf > /dev/null; then
    echo "failed: customize address for admin server"
    exit 1
fi

make run

admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
code=$(curl -v -k -i -m 20 -o /dev/null -s -w %{http_code} http://127.0.0.2:9181/apisix/admin/routes -H "X-API-KEY: $admin_key")

if [ ! $code -eq 200 ]; then
    echo "failed: failed to access admin"
    exit 1
fi

make stop

# rollback to the default

git checkout conf/config.yaml

make init

set +ex

grep "listen 0.0.0.0:9080 ssl" conf/nginx.conf > /dev/null
if [ ! $? -eq 1 ]; then
    echo "failed: failed to rollback to the default admin config"
    exit 1
fi

set -ex

echo "passed: rollback to the default admin config"

# set allow_admin in conf/config.yaml

echo "
deployment:
    admin:
        allow_admin:
            - 127.0.0.9
" > conf/config.yaml

make init

count=`grep -c "allow 127.0.0.9" conf/nginx.conf`
if [ $count -eq 0 ]; then
    echo "failed: not found 'allow 127.0.0.9;' in conf/nginx.conf"
    exit 1
fi

echo "
deployment:
    admin:
        allow_admin: ~
" > conf/config.yaml

make init

count=`grep -c "allow all;" conf/nginx.conf`
if [ $count -eq 0 ]; then
    echo "failed: not found 'allow all;' in conf/nginx.conf"
    exit 1
fi

echo "passed: empty allow_admin in conf/config.yaml"

# missing admin key, allow any IP to access admin api

git checkout conf/config.yaml

echo '
deployment:
  admin:
    admin_key: ~
    allow_admin: ~
' > conf/config.yaml

make init > output.log 2>&1 | true

grep -E "ERROR: missing valid Admin API token." output.log > /dev/null
if [ ! $? -eq 0 ]; then
    echo "failed: should show 'ERROR: missing valid Admin API token.'"
    exit 1
fi

echo "pass: missing admin key and show ERROR message"

# missing admin key, only allow 127.0.0.0/24 to access admin api

echo '
deployment:
  admin:
    admin_key: ~
    allow_admin:
      - 127.0.0.0/24
' > conf/config.yaml

make init > output.log 2>&1 | true

if grep -E "ERROR: missing valid Admin API token." output.log > /dev/null; then
    echo "failed: should not show 'ERROR: missing valid Admin API token.'"
    exit 1
fi

echo '
deployment:
  admin:
    admin_key: ~
    allow_admin:
      - 0.0.0.0/0
      - 127.0.0.0/24
' > conf/config.yaml

make init > output.log 2>&1 | true

if ! grep -E "ERROR: missing valid Admin API token." output.log > /dev/null; then
    echo "failed: should show 'ERROR: missing valid Admin API token.'"
    exit 1
fi

echo "pass: missing admin key and only allow 127.0.0.0/24 to access admin api"

# allow any IP to access admin api with empty admin_key, when admin_key_required=true

git checkout conf/config.yaml

echo '
deployment:
  admin:
    admin_key_required: true
    admin_key: ~
    allow_admin:
      - 0.0.0.0/0
' > conf/config.yaml

make init > output.log 2>&1 | true

if ! grep -E "ERROR: missing valid Admin API token." output.log > /dev/null; then
    echo "failed: should show 'ERROR: missing valid Admin API token.'"
    exit 1
fi

echo '
deployment:
  admin:
    admin_key_required: false
    admin_key: ~
    allow_admin:
      - 0.0.0.0/0
' > conf/config.yaml

make init > output.log 2>&1 | true

if grep -E "ERROR: missing valid Admin API token." output.log > /dev/null; then
    echo "failed: should not show 'ERROR: missing valid Admin API token.'"
    exit 1
fi

if ! grep -E "Warning! Admin key is bypassed" output.log > /dev/null; then
    echo "failed: should show 'Warning! Admin key is bypassed'"
    exit 1
fi

echo '
deployment:
  admin:
    admin_key_required: invalid-value
' > conf/config.yaml

make init > output.log 2>&1 | true

if grep -E "path[deployment->admin->admin_key_required] expect: boolean, but got: string" output.log > /dev/null; then
    echo "check admin_key_required value failed: should show 'expect: boolean, but got: string'"
    exit 1
fi

echo "pass: allow empty admin_key, when admin_key_required=false"

# admin api, allow any IP but use default key

cat > conf/config.yaml <<'EOF'
deployment:
  admin:
    allow_admin: ~
    admin_key:
      - name: "admin"
        key: ''
        role: admin
EOF

make init > output.log 2>&1 | true

grep -E "WARNING: using empty Admin API." output.log > /dev/null
if [ ! $? -eq 0 ]; then
    echo "failed: need to show `WARNING: using fixed Admin API token has security risk`"
    exit 1
fi

echo "pass: show WARNING message if the user uses empty key"

# auto-generate CSPRNG admin keys for empty admin entries, preserve explicit/viewer keys, and keep stable across reload
git checkout conf/config.yaml

cat > conf/config.yaml <<'EOF'
deployment:
  admin:
    admin_key:
      - name: admin-1
        key: ""
        role: admin
      - name: admin-2
        key: ""
        role: admin
      - name: admin-explicit
        key: "explicit-cli-admin-key"
        role: admin
      - name: viewer-empty
        key: ""
        role: viewer
EOF

make init
make run
wait_for_pidfile logs/nginx.pid
wait_for_tcp 127.0.0.1 9180

set +x
gen_key_1=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
gen_key_2=$(yq '.deployment.admin.admin_key[1].key' conf/config.yaml | sed 's/"//g')
explicit_key=$(yq '.deployment.admin.admin_key[2].key' conf/config.yaml | sed 's/"//g')
viewer_key=$(yq '.deployment.admin.admin_key[3].key' conf/config.yaml | sed 's/"//g')

if ! printf '%s\n' "$gen_key_1" | grep -Eq '^[0-9a-f]{32}$' || [ "$gen_key_1" = "00000000000000000000000000000000" ]; then
    unset gen_key_1 gen_key_2 explicit_key viewer_key
    set -x
    make stop
    echo "failed: first auto-generated admin key is not a valid non-zero 32-char lowercase hex string"
    exit 1
fi

if ! printf '%s\n' "$gen_key_2" | grep -Eq '^[0-9a-f]{32}$' || [ "$gen_key_2" = "00000000000000000000000000000000" ]; then
    unset gen_key_1 gen_key_2 explicit_key viewer_key
    set -x
    make stop
    echo "failed: second auto-generated admin key is not a valid non-zero 32-char lowercase hex string"
    exit 1
fi

if [ "$gen_key_1" = "$gen_key_2" ]; then
    unset gen_key_1 gen_key_2 explicit_key viewer_key
    set -x
    make stop
    echo "failed: multiple auto-generated admin keys must be independently generated"
    exit 1
fi

if [ "$explicit_key" != "explicit-cli-admin-key" ] || [ -n "$viewer_key" ]; then
    unset gen_key_1 gen_key_2 explicit_key viewer_key
    set -x
    make stop
    echo "failed: explicit admin key or empty viewer key was unexpectedly modified"
    exit 1
fi

code_1=$(curl -s -m 20 -o /dev/null -w "%{http_code}" http://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: $gen_key_1")
code_2=$(curl -s -m 20 -o /dev/null -w "%{http_code}" http://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: $gen_key_2")
code_explicit=$(curl -s -m 20 -o /dev/null -w "%{http_code}" http://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: $explicit_key")
set -x

if [ "$code_1" != "200" ] || [ "$code_2" != "200" ] || [ "$code_explicit" != "200" ]; then
    unset gen_key_1 gen_key_2 explicit_key viewer_key
    make stop
    echo "failed: Admin API rejected generated or explicit admin key"
    exit 1
fi

master_pid=$(cat logs/nginx.pid)
old_workers=$(pgrep -P "$master_pid" -f "nginx: worker process" || true)
if [ -z "$old_workers" ]; then
    unset gen_key_1 gen_key_2 explicit_key viewer_key
    make stop
    echo "failed: no worker process found before reload"
    exit 1
fi
err_log_offset=$(( $(wc -c < logs/error.log) + 1 ))

make reload

reload_settled=0
for _ in $(seq 1 100); do
    still_old=0
    while IFS= read -r wp; do
        if [ -n "$wp" ] && kill -0 "$wp" 2>/dev/null; then
            still_old=1
            break
        fi
    done <<< "$old_workers"
    new_workers=$(pgrep -P "$master_pid" -f "nginx: worker process" || true)
    if [ "$still_old" -eq 0 ] && [ -n "$new_workers" ]; then
        reload_settled=1
        break
    fi
    sleep 0.1
done

if [ "$reload_settled" -ne 1 ] || tail -c "+$err_log_offset" logs/error.log | grep -Fq "init_by_lua error"; then
    unset gen_key_1 gen_key_2 explicit_key viewer_key
    make stop
    echo "failed: nginx reload did not complete cleanly"
    exit 1
fi

set +x
reloaded_key_1=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
reloaded_key_2=$(yq '.deployment.admin.admin_key[1].key' conf/config.yaml | sed 's/"//g')
code_after_reload_1=$(curl -s -m 20 -o /dev/null -w "%{http_code}" http://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: $reloaded_key_1")
code_after_reload_2=$(curl -s -m 20 -o /dev/null -w "%{http_code}" http://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: $reloaded_key_2")
code_after_reload_empty=$(curl -s -m 20 -o /dev/null -w "%{http_code}" http://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: ")
if [ "$reloaded_key_1" != "$gen_key_1" ] || [ "$reloaded_key_2" != "$gen_key_2" ] ||
   [ "$code_after_reload_1" != "200" ] || [ "$code_after_reload_2" != "200" ] || [ "$code_after_reload_empty" != "401" ]; then
    unset gen_key_1 gen_key_2 explicit_key viewer_key reloaded_key_1 reloaded_key_2
    set -x
    make stop
    echo "failed: auto-generated admin keys changed or stopped authenticating after reload"
    exit 1
fi
unset gen_key_1 gen_key_2 explicit_key viewer_key reloaded_key_1 reloaded_key_2
set -x

make stop

echo "pass: auto-generate CSPRNG admin keys and preserve explicit/viewer entries"

# admin_listen set
echo '
deployment:
  admin:
    admin_listen:
      port: 9180
' > conf/config.yaml

rm logs/error.log
make init
make run

admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
code=$(curl -v -k -i -m 20 -o /dev/null -s -w %{http_code} http://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: $admin_key")
make stop

if [ ! $code -eq 200 ]; then
    echo "failed: failed to access admin"
    exit 1
fi

if grep -E 'using uninitialized ".+" variable while logging request' logs/error.log; then
    echo "failed: uninitialized variable found during writing access log"
    exit 1
fi

echo "pass: uninitialized variable not found during writing access log (admin_listen set)"

# Admin API can only be used with etcd config_provider
## if role is data_plane, and config_provider is yaml, then enable_admin is set to false
echo '
apisix:
    enable_admin: true
deployment:
    role: data_plane
    role_data_plane:
        config_provider: yaml
' > conf/config.yaml

out=$(make init 2>&1 || true)
if echo "$out" | grep "Admin API can only be used with etcd config_provider"; then
    echo "failed: Admin API can only be used with etcd config_provider"
    exit 1
fi

echo "passed: Admin API can only be used with etcd config_provider"

# disable Admin API and init plugins syncer
echo '
apisix:
  enable_admin: false
' > conf/config.yaml

rm logs/error.log
make init
make run
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')


make init

if grep -E "failed to fetch data from etcd" logs/error.log; then
    echo "failed: should sync /apisix/plugins from etcd when disabling admin normal"
    exit 1
fi

make stop

echo "pass: sync /apisix/plugins from etcd when disabling admin successfully"



# ignore changes to /apisix/plugins/ due to init_etcd
echo '
apisix:
  enable_admin: true
plugins:
  - public-api
  - node-status
nginx_config:
  error_log_level:  info
' > conf/config.yaml

rm logs/error.log
make init
make run

admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
# initialize node-status public API routes #1
code=$(curl -v -k -i -m 20 -o /dev/null -s -w %{http_code} -X PUT http://127.0.0.1:9180/apisix/admin/routes/node-status \
    -H "X-API-KEY: $admin_key" \
    -d "{
        \"uri\": \"/apisix/status\",
        \"plugins\": {
            \"public-api\": {}
        }
    }")
if [ ! $code -lt 300 ]; then
    echo "failed: initialize node status public API failed #1"
    exit 1
fi

sleep 0.5

# first time check node status api
code=$(curl -v -k -i -m 20 -o /dev/null -s -w %{http_code} http://127.0.0.1:9080/apisix/status)
if [ ! $code -eq 200 ]; then
    echo "failed: first time check node status api failed #1"
    exit 1
fi

# mock another instance init etcd dir
make init
sleep 1

admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
# initialize node-status public API routes #2
code=$(curl -v -k -i -m 20 -o /dev/null -s -w %{http_code} -X PUT http://127.0.0.1:9180/apisix/admin/routes/node-status \
    -H "X-API-KEY: $admin_key" \
    -d "{
        \"uri\": \"/apisix/status\",
        \"plugins\": {
            \"public-api\": {}
        }
    }")
if [ ! $code -eq 200 ]; then
    echo "failed: initialize node status public API failed #2"
    exit 1
fi

sleep 0.5

# second time check node status api
code=$(curl -v -k -i -m 20 -o /dev/null -s -w %{http_code} http://127.0.0.1:9080/apisix/status)
if [ ! $code -eq 200 ]; then
    echo "failed: second time check node status api failed #1"
    exit 1
fi

make stop

echo "pass: ignore changes to /apisix/plugins/ due to init_etcd successfully"


# accept changes to /apisix/plugins when enable_admin is false
echo '
apisix:
  enable_admin: false
plugins:
  - public-api
  - node-status
stream_plugins:
' > conf/config.yaml

rm logs/error.log
make init
make run
admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')


# first time check node status api
code=$(curl -v -k -i -m 20 -o /dev/null -s -w %{http_code} http://127.0.0.1:9080/apisix/status)
if [ ! $code -eq 200 ]; then
    echo "failed: first time check node status api failed #2"
    exit 1
fi

sleep 0.5

# check http plugins load list
if ! grep logs/error.log -E -e 'new plugins: {"public-api":true,"node-status":true}' \
   -e 'new plugins: {"node-status":true,"public-api":true}'; then
    echo "failed: first time load http plugins list failed"
    exit 1
fi

# check stream plugins(no plugins under stream, it will be added below)
if grep -E 'failed to read stream plugin list from local file' logs/error.log; then
    echo "failed: first time load stream plugins list failed"
    exit 1
fi

# mock another instance add /apisix/plugins
res=$(etcdctl put "/apisix/plugins" '[{"name":"node-status"},{"name":"example-plugin"},{"name":"public-api"},{"stream":true,"name":"mqtt-proxy"}]')
if [[ $res != "OK" ]]; then
    echo "failed: failed to set /apisix/plugins to add more plugins"
    exit 1
fi

sleep 0.5

# second time check node status api
code=$(curl -v -k -i -m 20 -o /dev/null -s -w %{http_code} http://127.0.0.1:9080/apisix/status)
if [ ! $code -eq 200 ]; then
    echo "failed: second time check node status api failed #2"
    exit 1
fi

# check http plugins load list
if ! grep logs/error.log -E -e 'new plugins: {"public-api":true,"node-status":true}' \
   -e 'new plugins: {"node-status":true,"public-api":true}'; then
    echo "failed: second time load http plugins list failed"
    exit 1
fi

# check stream plugins load list
if ! grep -E 'new plugins: {.*example-plugin' logs/error.log; then
    echo "failed: second time load stream plugins list failed"
    exit 1
fi


if grep -E 'new plugins: {}' logs/error.log; then
    echo "failed: second time load plugins list failed"
    exit 1
fi

make stop

echo "pass: accept changes to /apisix/plugins successfully"

# validate Admin API key entries when loading the configuration

assert_invalid_admin_key() {
    local label="$1"
    local entry="$2"
    cat > conf/config.yaml <<EOF
deployment:
  admin:
    admin_key:
$entry
EOF

    if make init > output.log 2>&1; then
        echo "failed: make init should refuse $label"
        exit 1
    fi

    if ! grep -F "invalid deployment traditional configuration:" output.log > /dev/null; then
        echo "failed: should report a configuration error for $label"
        exit 1
    fi
}

assert_invalid_admin_key "the role Admin" '      - name: ops
        key: ops-key-for-the-role-check
        role: Admin'
assert_invalid_admin_key "a missing role" '      - name: ops
        key: ops-key-for-the-role-check'
assert_invalid_admin_key "an entry that is not a map" '      - entry'
assert_invalid_admin_key "a numeric key" '      - role: admin
        key: 123'
assert_invalid_admin_key "a boolean key" '      - role: admin
        key: false'
assert_invalid_admin_key "a map as a key" '      - role: admin
        key: {value: example}'
assert_invalid_admin_key "an array as a key" '      - role: admin
        key: [example]'

echo "pass: refuse invalid Admin API key entries in the configuration schema"

cat > conf/config.yaml <<'EOF'
deployment:
  admin:
    admin_key_required: false
    admin_key:
      - name: ops
        key: ops-key-for-the-role-check
        role: Admin
      - name: norole
        key: norole-key-for-the-role-check
EOF

if ! make init > output.log 2>&1; then
    echo "failed: should accept unused roles when admin_key_required is false"
    exit 1
fi

echo "pass: do not check key entries when admin_key_required is false"

# an empty key of another role than admin is reported, also with the default allow_admin

git checkout conf/config.yaml

echo '
deployment:
  admin:
    admin_key:
      - name: admin
        key: admin-key-for-the-empty-key-check
        role: admin
      - name: viewer
        key: ""
        role: viewer
      - name: viewer2
        role: viewer
      - name: viewer3
        key: null
        role: viewer
' > conf/config.yaml

if ! make init > output.log 2>&1; then
    echo "failed: make init should accept an empty viewer key"
    exit 1
fi

if ! grep -F "WARNING: Admin API key viewer is empty, so it does not match any request." output.log > /dev/null; then
    echo "failed: should warn about the empty viewer key"
    exit 1
fi

if ! grep -F "WARNING: Admin API key viewer2 is empty, so it does not match any request." output.log > /dev/null; then
    echo "failed: should warn about a viewer entry without a key"
    exit 1
fi

if ! grep -F "WARNING: Admin API key viewer3 is empty, so it does not match any request." output.log > /dev/null; then
    echo "failed: should warn about a null viewer key"
    exit 1
fi

echo "pass: warn about an empty, missing or null key of the viewer role"
