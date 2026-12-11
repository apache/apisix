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

# apisix.enable_rust_module is true by default: the CLI loads
# ngx_http_apisix_rs_module from the modules directory of the APISIX home,
# where "make rust-module" builds it

git checkout conf/config.yaml

make init

if ! grep -E "^load_module $(pwd)/modules/ngx_http_apisix_rs_module.so;$" conf/nginx.conf > /dev/null; then
    echo "failed: nginx.conf does not load ngx_http_apisix_rs_module"
    exit 1
fi

echo "passed: ngx_http_apisix_rs_module is loaded by default"

# a missing module is an error

mv modules/ngx_http_apisix_rs_module.so modules/ngx_http_apisix_rs_module.so.bak
out=$(make init 2>&1 || true)
mv modules/ngx_http_apisix_rs_module.so.bak modules/ngx_http_apisix_rs_module.so

if ! echo "$out" | grep -F "ngx_http_apisix_rs_module is not found at $(pwd)/modules/ngx_http_apisix_rs_module.so: build it with \`make rust-module\`, or set apisix.enable_rust_module to false" > /dev/null; then
    echo "failed: a missing ngx_http_apisix_rs_module is not an error"
    exit 1
fi

echo "passed: a missing ngx_http_apisix_rs_module is an error"

# unless it is disabled

echo '
apisix:
    enable_rust_module: false
' > conf/config.yaml

mv modules/ngx_http_apisix_rs_module.so modules/ngx_http_apisix_rs_module.so.bak
out=$(make init 2>&1) || rc=$?
mv modules/ngx_http_apisix_rs_module.so.bak modules/ngx_http_apisix_rs_module.so

if [ -n "${rc:-}" ]; then
    echo "$out"
    echo "failed: apisix init fails with apisix.enable_rust_module false"
    exit 1
fi

if grep "ngx_http_apisix_rs_module" conf/nginx.conf > /dev/null; then
    echo "failed: nginx.conf loads ngx_http_apisix_rs_module, with apisix.enable_rust_module false"
    exit 1
fi

echo "passed: ngx_http_apisix_rs_module is not loaded with apisix.enable_rust_module false"
