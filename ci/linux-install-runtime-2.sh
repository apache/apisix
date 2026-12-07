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

# Install apisix-runtime 2.x and apisix-runtime-dev from the
# api7/apisix-build-tools release pinned in ci/runtime.lock, and check that
# the installed -dev tree has the pinned ABI fingerprint.
set -euo pipefail

. ./ci/runtime.lock

case "$(uname -m)" in
    x86_64|amd64)  deb_arch=amd64; arch_var=AMD64 ;;
    arm64|aarch64) deb_arch=arm64; arch_var=ARM64 ;;
    *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

version="$APISIX_RUNTIME_2_VERSION"
# A pre-release such as 2.0.0-alpha.1 is packaged as 2.0.0~alpha.1, and
# GitHub turns the "~" of a release asset name into ".".
asset_version=$(echo "$version" | sed 's/-/./')
release="https://github.com/api7/apisix-build-tools/releases/download/apisix-runtime%2F${version}"

debs=()
for pkg in apisix-runtime apisix-runtime-dev; do
    if [ "$pkg" == apisix-runtime ]; then
        sha_var="APISIX_RUNTIME_2_DEB_SHA256_${arch_var}"
    else
        sha_var="APISIX_RUNTIME_2_DEV_DEB_SHA256_${arch_var}"
    fi
    name="${pkg}_${asset_version}-0.debianbookworm-slim_${deb_arch}.deb"
    wget --no-verbose --tries=3 --retry-connrefused "$release/$name" -O "/tmp/$name"
    echo "${!sha_var}  /tmp/$name" | sha256sum -c -
    debs+=("/tmp/$name")
done
sudo apt-get install -y "${debs[@]}"
rm -f "${debs[@]}"

manifest=/usr/local/openresty/dev/build-manifest.json
abi=$(sed -n 's/.*"abi_fingerprint": "\([0-9a-f]*\)".*/\1/p' "$manifest")
abi_var="APISIX_RUNTIME_2_ABI_${arch_var}"
if [ "$abi" != "${!abi_var}" ]; then
    echo "apisix-runtime-dev has ABI fingerprint $abi, ci/runtime.lock pins ${!abi_var}" >&2
    exit 1
fi
echo "installed apisix-runtime $version, ABI $abi"
