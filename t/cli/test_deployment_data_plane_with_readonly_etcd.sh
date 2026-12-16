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

# clean etcd data
etcdctl del / --prefix

# non data_plane can prepare dirs when init etcd
echo '
deployment:
    role: traditional
    role_traditional:
        config_provider: etcd
    etcd:
        host:
            - http://127.0.0.1:2379
        prefix: /apisix
        timeout: 30
' >conf/config.yaml

out=$(make init 2>&1 || true)
if ! echo "$out" | grep 'trying to initialize the data of etcd'; then
    echo "failed: non data_plane should init the data of etcd"
    exit 1
fi
echo "passed: non data_plane can init the data of etcd"

# Seed an old plugin list so startup has to reconcile it.
etcdctl put /apisix/plugins '[{"name":"serverless-pre-function"}]'

# start apisix to test non data_plane can work with etcd
make run
sleep 3

admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
curl -o /dev/null -s -w %{http_code} -i http://127.0.0.1:9180/apisix/admin/routes/1 -H "X-API-KEY: $admin_key" -X PUT -d '
{
    "upstream": {
        "nodes": {
            "127.0.0.1:1980": 1
        },
        "type": "roundrobin"
    },
    "uri": "/hello",
    "plugins": {
        "serverless-pre-function": {
            "phase": "rewrite",
            "functions": ["
                return function(conf, ctx)
                    local core = require(\"apisix.core\")
                    return core.response.exit(200)
                end
            "]
        }
    }
}'

# check can access the route
code=$(curl -o /dev/null -s -w %{http_code} http://127.0.0.1:9080/hello)
if [ ! "$code" -eq 200 ]; then
    echo "failed: non data_plane should be able to access the route"
    exit 1
fi
echo "passed: non data_plane can work with etcd"

etcdctl get /apisix/plugins --print-value-only | jq -es 'any(.[][]; .name == "key-auth")'
echo "passed: traditional startup reconciled /plugins"

# prepare for data_plane with etcd
# stop apisix
make stop
sleep 3

# The data plane can reach writable etcd in this part of the test. A write
# would change the revision even if it put back the same plugin list.
etcdctl put /apisix/plugins '[{"name":"serverless-pre-function"}]'
cluster_revision() {
    etcdctl get /apisix/plugins -w json | jq -er '.header.revision'
}
before_dp=$(cluster_revision)

# data_plane can skip initializing the data of etcd
echo '
nginx_config:
    worker_processes: 1
deployment:
    role: data_plane
    role_data_plane:
        config_provider: etcd
    etcd:
        host:
            - http://127.0.0.1:2379
        prefix: /apisix
        timeout: 30
' >conf/config.yaml

out=$(make init 2>&1 || true)
if echo "$out" | grep 'trying to initialize the data of etcd'; then
    echo "failed: data_plane should not init the data of etcd"
    exit 1
fi
if ! echo "$out" | grep 'access from the data plane to etcd should be read-only, skip initializing the data of etcd'; then
    echo "failed: data_plane should skip initializing the data of etcd"
    exit 1
fi
echo "passed: data_plane can skip initializing the data of etcd"

# start apisix to test data_plane can work with etcd
make run
sleep 3

code=$(curl -o /dev/null -s -w %{http_code} http://127.0.0.1:9080/hello)
if [ ! "$code" -eq 200 ]; then
    echo "failed: data_plane should be able to access the route when using etcd"
    exit 1
fi
echo "passed: data_plane can work with etcd"

# The watcher applies the stored list on startup. Control API reload reads
# the local list (which includes key-auth). Wait for each to take effect.
wait_for_dp_key_auth() {
    local enabled=$1
    for _ in $(seq 1 50); do
        if curl -fsS http://127.0.0.1:9090/v1/schema | jq -es --argjson enabled "$enabled" \
            'any(.[]; (.plugins | has("serverless-pre-function")) and
                      ((.plugins | has("key-auth")) == $enabled))' >/dev/null; then
            return 0
        fi
        sleep 0.2
    done
    echo "failed: expected data plane key-auth enabled=$enabled" >&2
    return 1
}
wait_for_dp_key_auth false
curl -fsS -X PUT http://127.0.0.1:9090/v1/plugins/reload
wait_for_dp_key_auth true
# New workers must read the stored list again after a gateway reload.
make reload
wait_for_dp_key_auth false

# prepare for fine-grained etcd RBAC isolation (control_plane readwrite vs data_plane read-only)
# stop apisix
make stop
sleep 3

if [ "$(cluster_revision)" != "$before_dp" ]; then
    echo "failed: data plane startup or reload wrote to etcd"
    exit 1
fi
echo "passed: data plane startup and both reloads kept the etcd revision unchanged"

cleanup_etcd_auth() {
    local rc=$?
    set +e
    if [ "$rc" -gt 0 ]; then
        check_failure
    fi
    make stop >/dev/null 2>&1 || true
    etcdctl --user=root:test auth disable >/dev/null 2>&1 || true
    etcdctl user delete apisix-control-plane >/dev/null 2>&1 || true
    etcdctl role delete control-plane-role >/dev/null 2>&1 || true
    etcdctl user delete apisix-data-plane >/dev/null 2>&1 || true
    etcdctl role delete data-plane-role >/dev/null 2>&1 || true
    etcdctl user delete root >/dev/null 2>&1 || true
    etcdctl role delete root >/dev/null 2>&1 || true
    git checkout conf/config.yaml >/dev/null 2>&1 || true
}
trap cleanup_etcd_auth EXIT

# add root user to manage auth
etcdctl user add "root:test"
etcdctl role add root
etcdctl user grant-role root root
# add control-plane user with readwrite access to /apisix
etcdctl user add "apisix-control-plane:test"
etcdctl role add control-plane-role
etcdctl role grant-permission --prefix=true control-plane-role readwrite /apisix
etcdctl user grant-role apisix-control-plane control-plane-role
# add data-plane user with read-only access to /apisix
etcdctl user add "apisix-data-plane:test"
etcdctl role add data-plane-role
etcdctl role grant-permission --prefix=true data-plane-role read /apisix
etcdctl user grant-role apisix-data-plane data-plane-role
# enable auth
etcdctl auth enable

# verify etcd RBAC genuinely rejects writes from apisix-data-plane credentials
if etcdctl --user=apisix-data-plane:test put /apisix/rbac_probe 1 >/dev/null 2>&1; then
    echo "failed: apisix-data-plane user must not have etcd write permission"
    exit 1
fi
echo "passed: etcd RBAC blocks direct writes from apisix-data-plane user"

# control_plane with readwrite RBAC user can init etcd and write routes via Admin API
echo '
plugins:
    - prometheus
    - serverless-pre-function
    - server-info
deployment:
    role: control_plane
    role_control_plane:
        config_provider: etcd
    etcd:
        host:
            - http://127.0.0.1:2379
        user: apisix-control-plane
        password: test
        prefix: /apisix
        timeout: 30
' >conf/config.yaml

out=$(make init 2>&1 || true)
if ! echo "$out" | grep 'trying to initialize the data of etcd'; then
    echo "failed: control_plane should init the data of etcd with readwrite RBAC"
    exit 1
fi

make run
sleep 3

admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
code=$(curl -o /dev/null -s -w "%{http_code}" http://127.0.0.1:9180/apisix/admin/routes/2 -H "X-API-KEY: $admin_key" -X PUT -d '
{
    "upstream": {
        "nodes": {
            "127.0.0.1:1980": 1
        },
        "type": "roundrobin"
    },
    "uri": "/hello-rbac",
    "plugins": {
        "serverless-pre-function": {
            "phase": "rewrite",
            "functions": ["
                return function(conf, ctx)
                    local core = require(\"apisix.core\")
                    core.etcd.set(\"/dp_write_attempt\", \"blocked\")
                    return core.response.exit(200)
                end
            "]
        }
    }
}')
if [ ! "$code" -eq 201 ] && [ ! "$code" -eq 200 ]; then
    echo "failed: control_plane Admin API should write route with readwrite RBAC, got $code"
    exit 1
fi
echo "passed: control_plane Admin API can write to etcd with readwrite RBAC"

etcdctl --user=apisix-control-plane:test get /apisix/plugins --print-value-only | jq -es '
    any(.[]; ([.[] | select(.stream != true) | .name] | sort) ==
             ["prometheus", "server-info", "serverless-pre-function"])'
echo "passed: control plane startup reconciled /plugins"

make stop
sleep 3

# data_plane can skip initializing the data when using read-only etcd
echo '
apisix:
    enable_control: true
plugins:
    - prometheus
    - serverless-pre-function
    - server-info
deployment:
    role: data_plane
    role_data_plane:
        config_provider: etcd
    etcd:
        host:
            - http://127.0.0.1:2379
        user: apisix-data-plane
        password: test
        prefix: /apisix
        timeout: 30
' >conf/config.yaml

out=$(make init 2>&1 || true)
if echo "$out" | grep 'trying to initialize the data of etcd'; then
    echo "failed: data_plane should not init the data of etcd (read-only)"
    exit 1
fi
if ! echo "$out" | grep 'access from the data plane to etcd should be read-only, skip initializing the data of etcd'; then
    echo "failed: data_plane should skip initializing the data of etcd (read-only)"
    exit 1
fi
echo "passed: data_plane can skip initializing the data of etcd (read-only)"

# clear previous error log so startup errors on read-only DP are caught cleanly
rm -f logs/error.log

# start apisix to test data_plane can work with read-only etcd
make run
sleep 3

if grep '\[error\]' logs/error.log >/dev/null 2>&1; then
    echo "failed: data_plane should start cleanly without error logs under read-only etcd RBAC"
    cat logs/error.log
    exit 1
fi
echo "passed: data_plane starts cleanly without error logs under read-only etcd RBAC"

sinfo=""
for _ in $(seq 1 20); do
    sinfo=$(curl -s http://127.0.0.1:9090/v1/server_info)
    if echo "$sinfo" | grep -E '"etcd_version":"[0-9]+\.[0-9]+' >/dev/null 2>&1; then
        break
    fi
    sleep 0.2
done
if ! echo "$sinfo" | grep -E '"etcd_version":"[0-9]+\.[0-9]+' >/dev/null 2>&1; then
    echo "failed: server-info Control API should report concrete etcd_version under read-only etcd RBAC, got: $sinfo"
    exit 1
fi
sinfo_etcd=$(etcdctl --user=root:test get /apisix/data_plane/server_info --prefix --keys-only)
if [ -n "$sinfo_etcd" ]; then
    echo "failed: server-info must not write /apisix/data_plane/server_info keys to etcd"
    exit 1
fi
echo "passed: server-info works locally under read-only etcd RBAC without etcd writes"

code=$(curl -o /dev/null -s -w "%{http_code}" http://127.0.0.1:9080/hello)
if [ ! "$code" -eq 200 ]; then
    echo "failed: data_plane should be able to access the route when using read-only etcd"
    exit 1
fi
echo "passed: data_plane can work with read-only etcd"

code=$(curl -o /dev/null -s -w "%{http_code}" http://127.0.0.1:9080/hello-rbac)
if [ ! "$code" -eq 200 ]; then
    echo "failed: data_plane should serve /hello-rbac while blocking plugin etcd write"
    exit 1
fi
if ! grep 'etcd write is only allowed in control plane admin context' logs/error.log >/dev/null 2>&1; then
    echo "failed: data_plane should block and log plugin etcd write attempt"
    exit 1
fi
dp_val=$(etcdctl --user=root:test get /apisix/dp_write_attempt --print-value-only)
if [ -n "$dp_val" ]; then
    echo "failed: /apisix/dp_write_attempt must not be written to etcd"
    exit 1
fi
echo "passed: data_plane blocks plugin etcd write under fine-grained etcd RBAC isolation"
