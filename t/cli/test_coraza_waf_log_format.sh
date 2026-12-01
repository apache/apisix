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

set -ex

# Only renders and checks the nginx configuration, in a temporary APISIX
# home so that the developer's conf/ and etcd stay as they are. A profile
# would make the CLI read conf/config-<profile>.yaml instead.
unset APISIX_PROFILE
src=$(pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for d in apisix bin deps; do
    ln -s "$src/$d" "$work/$d"
done
# only the base files, followed if they are links, and no config.yaml or
# .customized_config_path that would point the CLI elsewhere
mkdir "$work/conf"
for f in mime.types cert; do
    cp -RL "$src/conf/$f" "$work/conf/$f"
done
cd "$work"

# access_log_format may refer to the $coraza_waf_* variables in every
# deployment role. The control_plane role renders no proxy server, which
# declares them for each request.

check_conf() {
    mkdir -p logs
    out=$(./bin/apisix test 2>&1 || true)
    if ! echo "$out" | grep "configuration test is successful"; then
        echo "$out"
        echo "failed: $1: the access log format cannot refer to \$coraza_waf_status"
        exit 1
    fi
    echo "passed: $1: the access log format can refer to \$coraza_waf_status"
}

echo '
deployment:
    role: control_plane
    role_control_plane:
        config_provider: etcd
    etcd:
        prefix: "/apisix"
        host:
            - http://127.0.0.1:2379
nginx_config:
    http:
        access_log_format: "$remote_addr $status $coraza_waf_status $coraza_waf_tx_id"
' > conf/config.yaml
check_conf control_plane

echo '
nginx_config:
    http:
        access_log_format: "$remote_addr $status $coraza_waf_status $coraza_waf_tx_id"
' > conf/config.yaml
check_conf traditional
