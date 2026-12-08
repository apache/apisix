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

# Check ngx_http_apisix_rs_module.so built by "make rust-module":
#   - it exports only its module symbols and apisix_rs_* functions;
#   - it does not link OpenSSL, and openssl-sys is not in the dependency graph
#     (the Rust side uses rustls; nginx and Lua use the runtime's OpenSSL);
#   - nginx loads it, and Lua sees the version and the ABI fingerprint of the
#     installed apisix-runtime-dev through require("apisix.rs").
set -euo pipefail

OR_PREFIX=${OR_PREFIX:-/usr/local/openresty}
APISIX_RUNTIME_DEV=${APISIX_RUNTIME_DEV:-$OR_PREFIX/dev}
so=${1:-rust/target/release/ngx_http_apisix_rs_module.so}
nginx="$OR_PREFIX/nginx/sbin/nginx"
failures=0

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }

[ -f "$so" ] || { echo "$so not found, run make rust-module first" >&2; exit 2; }

unexpected=$(nm -D --defined-only "$so" | awk '{print $3}' \
    | grep -v -E '^(ngx_modules|ngx_module_names|ngx_module_order|ngx_http_apisix_rs_module|apisix_rs_[a-z0-9_]+)$' || true)
if [ -z "$unexpected" ]; then pass "exports only the module symbols and apisix_rs_* functions"
else fail "unexpected exported symbols: $(echo "$unexpected" | tr '\n' ' ')"; fi

dynamic=$(readelf -d "$so")
if grep -q -E 'NEEDED.*(libssl|libcrypto)' <<< "$dynamic"; then fail "links OpenSSL"
else pass "does not link OpenSSL"; fi

metadata=$(cargo metadata --manifest-path rust/Cargo.toml --locked --format-version 1)
if grep -q '"name":"openssl-sys"' <<< "$metadata"; then
    fail "openssl-sys is in the dependency graph"
else
    pass "openssl-sys is not in the dependency graph"
fi

abi=$(sed -n 's/.*"abi_fingerprint": "\([0-9a-f]*\)".*/\1/p' "$APISIX_RUNTIME_DEV/build-manifest.json")
prefix=$(mktemp -d)
chmod 755 "$prefix"
mkdir -p "$prefix/conf" "$prefix/logs"
cat > "$prefix/conf/nginx.conf" <<CONF
load_module $(cd "$(dirname "$so")" && pwd)/$(basename "$so");
worker_processes 1;
error_log logs/error.log notice;
pid logs/nginx.pid;
events {}
http {
    access_log off;
    server {
        listen 127.0.0.1:19080;
        location = /rs {
            content_by_lua_block {
                local rs = require("apisix.rs")
                ngx.print(rs.version, " ", rs.abi)
            }
        }
    }
}
CONF

if "$nginx" -p "$prefix" -c conf/nginx.conf -t 2> "$prefix/t.log"; then
    pass "nginx loads the module"
    "$nginx" -p "$prefix" -c conf/nginx.conf
    body=""
    for _ in $(seq 1 50); do
        body=$(curl -sS --max-time 5 http://127.0.0.1:19080/rs 2>/dev/null || true)
        [ -n "$body" ] && break
        sleep 0.2
    done
    if [ "${body#* }" == "$abi" ]; then pass "require(\"apisix.rs\") returns version and ABI: $body"
    else fail "require(\"apisix.rs\") returned \"$body\", expected the ABI $abi"; fi
    "$nginx" -p "$prefix" -c conf/nginx.conf -s quit
    for _ in $(seq 1 50); do [ -f "$prefix/logs/nginx.pid" ] || break; sleep 0.2; done
    if grep -E '\[(error|crit|alert|emerg)\]' "$prefix/logs/error.log"; then fail "errors in the error log (above)"
    else pass "no errors in the error log"; fi
else
    fail "nginx -t: $(cat "$prefix/t.log")"
fi

echo "== $failures failure(s)"
[ "$failures" -eq 0 ]
