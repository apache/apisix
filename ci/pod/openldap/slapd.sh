#!/bin/bash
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
# Mounted by docker-compose.plugin.yml as /opt/bitnami/openldap/bin/slapd,
# which the image puts ahead of the real binary on PATH.
#
# A daemonizing slapd releases its parent before its listener thread calls
# listen(), yet the image's setup sends ldapi:/// requests as soon as slapd
# returns. On a busy host such a request is refused, the setup aborts and the
# container exits before slapd ever serves a port. Return only once the
# listeners accept; ldapi:/// is the last of them to be opened.

set -o nounset

real_slapd=/opt/bitnami/openldap/sbin/slapd

for arg in "$@"; do
    if [[ "$arg" == "-d" ]]; then
        exec "$real_slapd" "$@"
    fi
done

"$real_slapd" "$@" || exit

# ldapsearch has no bound of its own on an accepted connection that is never
# answered, so each attempt may only use what is left of the 10s.
deadline=$((SECONDS + 10))
while :; do
    remaining=$((deadline - SECONDS))
    # timeout 0 would mean no limit at all.
    if ((remaining <= 0)); then
        break
    fi
    timeout -k 1 "$remaining" \
        ldapsearch -Y EXTERNAL -H ldapi:/// -b "" -s base -LLL >/dev/null 2>&1
    # 255 is LDAP_SERVER_DOWN: nothing accepts on the socket yet.
    # 124 and 137 mean the attempt ran out of time.
    case $? in
        255|124|137) sleep 0.1 ;;
        *) exit 0 ;;
    esac
done

echo "slapd: ldapi:/// is not answering after 10s" >&2
exit 1
