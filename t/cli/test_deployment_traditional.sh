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

# HTTP
echo '
deployment:
    role: traditional
    role_traditional:
        config_provider: etcd
    etcd:
        prefix: "/apisix"
        host:
            - http://127.0.0.1:2379
' > conf/config.yaml

make run
sleep 1

admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
code=$(curl -o /dev/null -s -w %{http_code} http://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: $admin_key")
make stop

if [ ! $code -eq 200 ]; then
    echo "failed: could not connect to etcd with http enabled"
    exit 1
fi

# Both HTTP and Stream
echo '
apisix:
    proxy_mode: http&stream
    enable_admin: true
    stream_proxy:
        tcp:
            - addr: 9100
deployment:
    role: traditional
    role_traditional:
        config_provider: etcd
    etcd:
        prefix: "/apisix"
        host:
            - http://127.0.0.1:2379
' > conf/config.yaml

make run
sleep 1

admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
code=$(curl -o /dev/null -s -w %{http_code} http://127.0.0.1:9180/apisix/admin/routes -H "X-API-KEY: $admin_key")
make stop

if [ ! $code -eq 200 ]; then
    echo "failed: could not connect to etcd with http & stream enabled"
    exit 1
fi

# Stream
echo '
apisix:
    enable_admin: false
    proxy_mode: stream
    stream_proxy:
        tcp:
            - addr: 9100
deployment:
    role: traditional
    role_traditional:
        config_provider: etcd
    etcd:
        prefix: "/apisix"
        host:
            - http://127.0.0.1:2379
' > conf/config.yaml

make run
sleep 1
make stop

if grep '\[error\]' logs/error.log; then
    echo "failed: could not connect to etcd with stream enabled"
    exit 1
fi

echo "passed: could connect to etcd"

# Both subsystems have an ip-restriction plugin. Seed only the Stream entry
# so the Admin-enabled node must restore the HTTP entry, even in Stream mode.
plugins_key=/apisix-stream-sync/plugins
plugin_version() {
    etcdctl get "$plugins_key" -w json | jq -er '.kvs[0].version'
}
wait_for_plugins() {
    local before=$1
    for _ in $(seq 1 50); do
        if [ "$(plugin_version)" -gt "$before" ]; then
            break
        fi
        sleep 0.2
    done
    test "$(plugin_version)" -eq "$((before + 1))"
    etcdctl get "$plugins_key" --print-value-only | jq -es '
        any(.[]; sort_by(.stream // false) ==
                 [{"name":"ip-restriction"}, {"name":"ip-restriction","stream":true}])'
}

stream_only='[{"name":"ip-restriction","stream":true}]'
for mode in stream 'http&stream'; do
    cat > conf/config.yaml <<EOF
apisix:
    proxy_mode: "$mode"
    enable_admin: true
    stream_proxy:
        tcp:
            - addr: 9100
nginx_config:
    worker_processes: 2
plugins: [ip-restriction]
stream_plugins: [ip-restriction]
deployment:
    role: traditional
    role_traditional:
        config_provider: etcd
    etcd:
        prefix: /apisix-stream-sync
        host: ["http://127.0.0.1:2379"]
EOF
    etcdctl put "$plugins_key" "$stream_only"
    before=$(plugin_version)
    make run
    wait_for_plugins "$before"
    echo "passed: $mode startup reconciled both plugin entries in a single write"

    if [ "$mode" = 'http&stream' ]; then
        # The Admin API returns before worker 0 publishes the local list.
        wait_for_tcp 127.0.0.1 9180
        admin_key=$(yq '.deployment.admin.admin_key[0].key' conf/config.yaml | sed 's/"//g')
        etcdctl put "$plugins_key" "$stream_only"
        before=$(plugin_version)
        curl -fsS --max-time 5 -X PUT http://127.0.0.1:9180/apisix/admin/plugins/reload \
            -H "X-API-KEY: $admin_key"
        wait_for_plugins "$before"
        # Leave the one-second reconciliation timer time to catch a missed broadcast.
        sleep 2
    fi

    make stop
    test "$(plugin_version)" -eq "$((before + 1))"
done

echo '
deployment:
    role: traditional
    role_traditional:
        config_provider: etcd
    etcd:
        host:
            - "https://admin.apisix.dev:22379"
        prefix: "/apisix"
        tls:
            verify: false
  ' > conf/config.yaml

out=$(make init 2>&1 || echo "ouch")
if ! echo "$out" | grep "bad certificate"; then
    echo "failed: apisix should echo \"bad certificate\""
    exit 1
fi

echo "passed: certificate verify fail expectedly"
