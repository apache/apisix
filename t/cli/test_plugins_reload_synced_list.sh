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

# Plugin hot reload on a data plane that serves no Admin API: such a node runs
# the plugin list synced from etcd /plugins, and PUT /v1/plugins/reload must
# keep running that list instead of the one in conf/config.yaml.

. ./t/cli/common.sh

ETCD_PREFIX=/apisix-test-plugins-reload-synced

clean_up_etcd() {
    etcdctl del "$ETCD_PREFIX" --prefix > /dev/null || true
}

trap 'clean_up; clean_up_etcd' EXIT

# fault-injection is only in the synced list, response-rewrite in both;
# response-rewrite tags every response with the pid of the worker serving it
PLUGINS_SYNCED='[{"name":"fault-injection"},{"name":"response-rewrite"}]'
PLUGINS_SYNCED_WITHOUT='[{"name":"response-rewrite"}]'

clean_up_etcd
etcdctl put "$ETCD_PREFIX/plugins" "$PLUGINS_SYNCED"
# port 9 (discard) is never listening: 502 means fault-injection did not run
etcdctl put "$ETCD_PREFIX/routes/1" '{
    "id": "1",
    "uri": "/hello",
    "plugins": {
        "fault-injection": {"abort": {"http_status": 200, "body": "injected"}},
        "response-rewrite": {"headers": {"set": {"X-Worker-Pid": "$pid"}}}
    },
    "upstream": {"nodes": {"127.0.0.1:9": 1}, "type": "roundrobin"}
}'

echo "
apisix:
    node_listen: 9080
    enable_control: true
deployment:
    role: data_plane
    role_data_plane:
        config_provider: etcd
    etcd:
        host:
            - http://127.0.0.1:2379
        prefix: $ETCD_PREFIX
nginx_config:
    worker_processes: 2
    error_log_level: info
plugins:
    - response-rewrite
" > conf/config.yaml

# one round of requests, each on a fresh connection: prints the distinct
# statuses, then the number of distinct worker pids that served them
sample() {
    local out
    out=$(for _ in $(seq 1 20); do
        curl -s --max-time 1 -o /dev/null -D - "http://127.0.0.1:9080/hello" \
            | tr -d '\r' \
            | awk 'NR == 1 { status = $2 }
                   tolower($1) == "x-worker-pid:" { pid = $2 }
                   END { print status, pid }'
    done)
    echo "$out" | cut -d' ' -f1 | sort -u
    echo "$out" | cut -d' ' -f2 | sort -u | wc -l | tr -d ' '
}

# deadline-bounded: every request in a round gives status $1, and the round
# reached both workers
wait_for_all_workers() {
    local i res
    { set +x; } 2>/dev/null
    for i in $(seq 1 50); do
        res=$(sample)
        if [ "$res" = "$1
2" ]; then
            set -x
            return 0
        fi
        sleep 0.2
    done
    set -x
    echo "failed: $2 (last round: $res)"
    exit 1
}

# the privileged agent reloads too, so only "worker process" children count
worker_pids() {
    ps --ppid "$(cat logs/nginx.pid)" -o pid=,args= | awk '/worker process/ { print $1 }'
}

# succeeds once each of the two workers has logged a reload
all_workers_reloaded_since() {
    # $1: byte offset in the error log to count from
    local pids pid
    pids=$(worker_pids)
    [ "$(echo "$pids" | wc -w)" = 2 ] || return 1
    for pid in $pids; do
        tail -c "+$1" logs/error.log \
            | grep -q " $pid#[0-9]*: .*start to hot reload plugins" || return 1
    done
}

make init
make run
wait_for_tcp 127.0.0.1 9080

wait_for_all_workers 200 "fault-injection from the synced list should run"

echo "passed: the synced plugin list is in effect before a reload"

offset=$(( $(wc -c < logs/error.log) + 1 ))
code=$(curl -s -o /dev/null -w '%{http_code}' -XPUT http://127.0.0.1:9090/v1/plugins/reload)
if [ "$code" != "200" ]; then
    echo "failed: the reload request was not accepted ($code)"
    exit 1
fi

for i in $(seq 1 50); do
    all_workers_reloaded_since $offset && break
    sleep 0.2
done
if ! all_workers_reloaded_since $offset; then
    echo "failed: not every worker reloaded the plugins"
    exit 1
fi

wait_for_all_workers 200 "fault-injection should still run after the reload"

echo "passed: the synced plugin list is kept across a reload"

etcdctl put "$ETCD_PREFIX/plugins" "$PLUGINS_SYNCED_WITHOUT"

wait_for_all_workers 502 "fault-injection should be unloaded once /plugins drops it"

echo "passed: removing the plugin from /plugins unloads it"

etcdctl put "$ETCD_PREFIX/plugins" "$PLUGINS_SYNCED"

wait_for_all_workers 200 "fault-injection should run again once /plugins lists it"

echo "passed: restoring the plugin in /plugins loads it again"
