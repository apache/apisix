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

for _ in $(seq 1 100); do
    ldapsearch -Y EXTERNAL -H ldapi:/// -b "" -s base -LLL >/dev/null 2>&1
    # 255 is LDAP_SERVER_DOWN: nothing accepts on the socket yet.
    if [[ $? -ne 255 ]]; then
        exit 0
    fi
    sleep 0.1
done

echo "slapd: ldapi:/// is not accepting connections after 10s" >&2
exit 1
