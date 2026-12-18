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

# Which listeners take over their session ticket keys, and what
# apisix.ssl.ssl_session_tickets means for the business listeners and for the
# Admin API, with and without a runtime that takes over the keys.

. ./t/cli/common.sh

exit_if_not_customed_nginx

# the server blocks of conf/nginx.conf that contain a line matching $1
server_block() {
    awk -v pat="$1" '
        function count(s, c) { return gsub(c, "", s) }
        !inside && /^[ \t]*server[ \t]*[{]/ { inside = 1; depth = 0; buf = "" }
        inside {
            buf = buf $0 "\n"
            depth += count($0, "[{]") - count($0, "[}]")
            if (depth == 0) {
                if (buf ~ pat) {
                    printf "%s", buf
                }
                inside = 0
            }
        }
    ' conf/nginx.conf
}

# expect <listen pattern> <tickets: on, off or none> <takeover: 0 or 1>
expect() {
    local block
    block=$(server_block "$1")
    if [ -z "$block" ]; then
        echo "failed: no server listens on $1"
        exit 1
    fi

    local on off marker
    on=$(echo "$block" | grep -c "ssl_session_tickets on;" || true)
    off=$(echo "$block" | grep -c "ssl_session_tickets off;" || true)
    marker=$(echo "$block" | grep -c "apisix_ssl_session_ticket_takeover on;" || true)
    local want
    case "$2" in
        on) want="1 0" ;;
        off) want="0 1" ;;
        none) want="0 0" ;;
    esac
    if [ "$on $off" != "$want" ]; then
        echo "failed: $1 tickets on/off $on $off, not $want ($2)"
        exit 1
    fi
    if [ "$marker" != "$3" ]; then
        echo "failed: $1 takeover is $marker, not $3"
        exit 1
    fi
}

# write conf/config.yaml with every kind of listener, and the given
# ssl_session_tickets value (or none)
write_conf() {
    local ssl=""
    if [ -n "$1" ]; then
        ssl="ssl:
        ssl_session_tickets: $1"
    fi

    echo "
apisix:
    proxy_mode: http&stream
    stream_proxy:
        tcp:
            - addr: 9100
              tls: true
            - addr: 9101
              tls_passthrough: true
            - addr: 9102
              tls: true
              tls_passthrough: true
            - 9103
    $ssl
deployment:
    admin:
        https_admin: true
        admin_api_mtls:
            admin_ssl_cert: '../t/certs/apisix_admin_ssl.crt'
            admin_ssl_cert_key: '../t/certs/apisix_admin_ssl.key'
plugin_attr:
    prometheus:
        export_addr:
            ip: 127.0.0.1
            port: 9091
" > conf/config.yaml
}

check() {
    local tickets="$1" admin="$2" business="$3" stream="$4" takeover="$5"

    write_conf "$tickets"
    make init

    expect "listen 0[.]0[.]0[.]0:9180 +ssl" "$admin" 0
    expect "listen 0[.]0[.]0[.]0:9443 +ssl +default_server" "$business" "$takeover"
    # Stream: direct TLS, the internal server that terminates a mixed listen
    expect "listen 9100 +ssl" "$stream" "$takeover"
    expect "listen unix:[^ ]*stls-t[0-9]*[.]sock +ssl" "$stream" "$takeover"
    # never: TLS passthrough and its mixed front, plain TCP, the Control API,
    # the Prometheus export
    expect "listen 9101[ ;]" none 0
    expect "listen 9102[ ;]" none 0
    expect "listen 127[.]0[.]0[.]1:9090[ ;]" none 0
    expect "listen 127[.]0[.]0[.]1:9091[ ;]" none 0

    local markers
    markers=$(grep -c "apisix_ssl_session_ticket_takeover on;" conf/nginx.conf || true)
    if [ "$markers" != $(( takeover * 3 )) ]; then
        echo "failed: $markers listeners take over the keys"
        exit 1
    fi

    # the Stream TLS listeners that take over keep a session cache
    local caches
    caches=$(grep -c "ssl_session_cache shared:STREAM_SSL:20m;" conf/nginx.conf || true)
    if [ "$caches" != $(( takeover * 2 )) ]; then
        echo "failed: $caches Stream TLS listeners have a session cache"
        exit 1
    fi
}

if ssl_session_ticket_takeover; then
    # the business listeners always issue tickets with the shared keys only,
    # the Admin API keeps its native ones when explicitly asked to
    check "" off off off 1
    check true on off off 1
    check false off off off 1
    echo "passed: the business TLS listeners take over their session ticket keys"

    # a native key file, set in a snippet or included from another file, is
    # ignored: the listeners start, NGINX logs an error and the shared keys
    # issue the tickets
    mkdir -p logs
    head -c 80 /dev/urandom > logs/ticket.key
    echo "ssl_session_ticket_key $PWD/logs/ticket.key;" > logs/ticket.conf
    shared=$(printf 'ticket-name-0001%064d' 0 | base64 -w0)
    json_file() {
        awk 'BEGIN { printf "\"" } { printf "%s\\n", $0 } END { printf "\"" }' "$1"
    }
    etcdctl put /apisix/ssls/1 "{\"cert\": $(json_file t/certs/apisix.crt), \
\"key\": $(json_file t/certs/apisix.key), \"snis\": [\"test.com\"]}" > /dev/null
    etcdctl put /apisix/stream_routes/1 \
        '{"upstream": {"nodes": {"127.0.0.1:2379": 1}, "type": "roundrobin"}}' > /dev/null
    etcdctl put /apisix/plugin_metadata/ssl-session-ticket \
        "{\"id\":\"ssl-session-ticket\",\"keys\":[\"$shared\"]}" > /dev/null

    # the name of the key of the TLSv1.2 ticket of a new session, if any
    ticket_of() {
        printf 'Q\n' | timeout 10 openssl s_client -connect "127.0.0.1:$1" -servername test.com \
            -tls1_2 -sess_out logs/sess > /dev/null 2>&1 || true
        openssl sess_id -in logs/sess -noout -text 2> /dev/null \
            | grep -A1 'TLS session ticket:' | grep -Eo 'ticket-name-[0-9]{4}' || true
    }
    resumed() {
        printf 'Q\n' | timeout 10 openssl s_client -connect "127.0.0.1:$1" -servername test.com \
            -tls1_2 -sess_in logs/sess 2>&1 | grep -q '^Reused,'
    }
    # until every worker has applied the keys, as the Control API tells
    wait_applied() {
        deadline=$(( $(date +%s) + 20 ))
        until curl -s --max-time 2 http://127.0.0.1:9090/v1/ssl_session_ticket | python3 -c '
import json, sys
d = json.load(sys.stdin)
sys.exit(0 if d.get("status") == "ok" and d.get("fully_applied") is True else 1)' 2> /dev/null
        do
            if [ "$(date +%s)" -ge "$deadline" ]; then
                echo "failed: the workers do not all apply the shared key ($line)"
                tail -n 30 logs/error.log
                exit 1
            fi
            sleep 0.5
        done
    }

    for line in "ssl_session_ticket_key $PWD/logs/ticket.key;" "include $PWD/logs/ticket.conf;"; do
        write_conf true
        echo "
nginx_config:
    http_server_configuration_snippet: |
        $line
    stream_configuration_snippet: |
        $line
" >> conf/config.yaml
        make init
        expect "listen 0[.]0[.]0[.]0:9443 +ssl +default_server" off 1
        expect "listen 9100 +ssl" off 1
        rm -f logs/error.log
        make run
        for port in 9443 9100; do
            deadline=$(( $(date +%s) + 20 ))
            until [ "$(ticket_of $port)" = ticket-name-0001 ]; do
                if [ "$(date +%s)" -ge "$deadline" ]; then
                    echo "failed: $port issues no ticket with the shared key ($line)"
                    tail -n 30 logs/error.log
                    exit 1
                fi
                sleep 0.5
            done
            wait_applied
            if ! resumed $port; then
                echo "failed: a session of $port does not resume ($line)"
                exit 1
            fi
        done
        # one per listener: the HTTPS, the Stream TLS and the mixed Stream ones
        count=$(grep -c '\[error\].*ignoring "ssl_session_ticket_key" (takeover configured at' \
                logs/error.log || true)
        if [ "$count" -lt 3 ]; then
            echo "failed: $count errors about the ignored ssl_session_ticket_key ($line)"
            exit 1
        fi
        make stop
        sleep 1
    done
    etcdctl del /apisix/ssls/1 > /dev/null
    etcdctl del /apisix/stream_routes/1 > /dev/null
    etcdctl del /apisix/plugin_metadata/ssl-session-ticket > /dev/null
    echo "passed: a native key file, set or included, is ignored for the shared keys"
else
    # as before: native tickets on the business HTTPS listener and the Admin
    # API when explicitly asked, Stream TLS at the native default
    check "" off off none 0
    check true on on none 0
    check false off off none 0
    echo "passed: without the takeover, the session tickets are native"
fi

# a string is not a boolean, even "false"
write_conf '"false"'
out=$(make init 2>&1 || true)
if ! echo "$out" | grep -q 'property "ssl_session_tickets" validation failed'; then
    echo "failed: the string \"false\" is accepted as apisix.ssl.ssl_session_tickets"
    exit 1
fi
echo "passed: apisix.ssl.ssl_session_tickets must be a boolean"
