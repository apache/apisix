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

# Install apisix-runtime 2.x, and optionally apisix-runtime-dev, from the
# api7/apisix-build-tools release pinned in ci/runtime.lock, and check that
# what is installed has the pinned version and ABI fingerprint.
#
# Usage: ci/linux-install-runtime-2.sh [package...]
#
# The packages are apisix-runtime and apisix-runtime-dev, or those of the
# debug build, apisix-runtime-debug and apisix-runtime-debug-dev. With no
# argument apisix-runtime and apisix-runtime-dev are installed. Running APISIX
# and its tests needs only the runtime; the -dev package is only needed to
# build dynamic modules such as ngx_http_apisix_rs_module.so.
#
# The nginx of the debug build is built with --with-debug and
# -DNGX_LUA_USE_ASSERT, so it has its own ABI fingerprint. Both builds install
# to /usr/local/openresty, so only one of them can be installed.
#
# Debian and Ubuntu install the .deb packages, which are built on Debian
# bookworm. RHEL 8 and 9, and the distributions rebuilt from them, install the
# .rpm package built for their major version, which has its own ABI
# fingerprint. Only apisix-runtime is pinned as an .rpm: "make deps" installs
# it (utils/install-dependencies.sh).
set -euo pipefail

. ./ci/runtime.lock

pkgs=("$@")
if [ ${#pkgs[@]} -eq 0 ]; then
    pkgs=(apisix-runtime apisix-runtime-dev)
fi

case "$(uname -m)" in
    x86_64|amd64)  deb_arch=amd64; rpm_arch=x86_64;  arch_var=AMD64 ;;
    arm64|aarch64) deb_arch=arm64; rpm_arch=aarch64; arch_var=ARM64 ;;
    *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

# el is empty on Debian and Ubuntu, and EL8 or EL9 on RHEL and its rebuilds.
os_ids=" $(. /etc/os-release && echo "${ID:-} ${ID_LIKE:-}") "
case "$os_ids" in
    *" debian "*|*" ubuntu "*)
        el=
        ;;
    *" rhel "*|*" centos "*|*" fedora "*)
        os_version=$(. /etc/os-release && echo "${VERSION_ID:-}")
        el="EL${os_version%%.*}"
        ;;
    *)
        echo "unsupported distribution: $(. /etc/os-release && echo "${PRETTY_NAME:-unknown}")" >&2
        exit 1
        ;;
esac

version="$APISIX_RUNTIME_2_VERSION"
# A pre-release such as 2.0.0-alpha.1 is packaged as 2.0.0~alpha.1, and
# GitHub turns the "~" of a release asset name into ".".
asset_version=${version/-/.}
release="https://github.com/api7/apisix-build-tools/releases/download/apisix-runtime%2F${version}"

files=()
install_dev=false
build=
for pkg in "${pkgs[@]}"; do
    case "$pkg" in
        apisix-runtime)
            sha_var="APISIX_RUNTIME_2_DEB_SHA256_${arch_var}"
            pkg_build=release
            ;;
        apisix-runtime-dev)
            sha_var="APISIX_RUNTIME_2_DEV_DEB_SHA256_${arch_var}"
            pkg_build=release
            install_dev=true
            ;;
        apisix-runtime-debug)
            sha_var="APISIX_RUNTIME_2_DEBUG_DEB_SHA256_${arch_var}"
            pkg_build=debug
            ;;
        apisix-runtime-debug-dev)
            sha_var="APISIX_RUNTIME_2_DEBUG_DEV_DEB_SHA256_${arch_var}"
            pkg_build=debug
            install_dev=true
            ;;
        *)
            echo "unknown package: $pkg (expected apisix-runtime, apisix-runtime-dev," \
                "apisix-runtime-debug or apisix-runtime-debug-dev)" >&2
            exit 1
            ;;
    esac
    if [ "${build:-$pkg_build}" != "$pkg_build" ]; then
        echo "cannot install ${pkgs[*]} together: they are of the release build" \
            "and of the debug build" >&2
        exit 1
    fi
    build=$pkg_build
    if [ -n "$el" ]; then
        if [ "$pkg" != apisix-runtime ]; then
            echo "only apisix-runtime is pinned for ${el,,}, not $pkg" >&2
            exit 1
        fi
        sha_var="APISIX_RUNTIME_2_${el}_RPM_SHA256_${arch_var}"
        if [ -z "${!sha_var:-}" ]; then
            echo "ci/runtime.lock pins no apisix-runtime package for ${el,,}" >&2
            exit 1
        fi
        name="${pkg}-${asset_version}-0.${el,,}.${rpm_arch}.rpm"
    else
        name="${pkg}_${asset_version}-0.debianbookworm-slim_${deb_arch}.deb"
    fi
    wget --no-verbose --tries=3 --retry-connrefused "$release/$name" -O "/tmp/$name"
    echo "${!sha_var}  /tmp/$name" | sha256sum -c -
    files+=("/tmp/$name")
done
if [ -n "$el" ]; then
    sudo yum install -y "${files[@]}"
else
    sudo apt-get install -y "${files[@]}"
fi
rm -f "${files[@]}"

if [ "$build" = debug ]; then
    runtime_pkg=apisix-runtime-debug
    abi_var="APISIX_RUNTIME_2_DEBUG_ABI_${arch_var}"
elif [ -n "$el" ]; then
    runtime_pkg=apisix-runtime
    abi_var="APISIX_RUNTIME_2_${el}_ABI_${arch_var}"
else
    runtime_pkg=apisix-runtime
    abi_var="APISIX_RUNTIME_2_ABI_${arch_var}"
fi
abi_pin=${!abi_var}

# nginx of apisix-runtime 2.x appends the fingerprint to the signature it
# requires of dynamic modules, so the runtime can be checked without
# apisix-runtime-dev.
nginx=/usr/local/openresty/nginx/sbin/nginx
runtime_version=$("$nginx" -V 2>&1 | tr ' ' '\n' | sed -n 's/^-DAPISIX_RUNTIME_VER=//p')
if [ "$runtime_version" != "$version" ]; then
    echo "installed $runtime_pkg is ${runtime_version:-unknown}, ci/runtime.lock pins $version" >&2
    exit 1
fi
abi=$({ grep -aoE 'apisix-abi:[0-9a-f]+' "$nginx" || true; } | sed 's/^apisix-abi://' | sort -u)
if [ "$abi" != "$abi_pin" ]; then
    echo "$runtime_pkg has ABI fingerprint ${abi:-none}, ci/runtime.lock pins $abi_pin" >&2
    exit 1
fi

if [ "$install_dev" = true ]; then
    manifest=/usr/local/openresty/dev/build-manifest.json
    abi=$(sed -n 's/.*"abi_fingerprint": "\([0-9a-f]*\)".*/\1/p' "$manifest")
    if [ "$abi" != "$abi_pin" ]; then
        echo "$runtime_pkg-dev has ABI fingerprint $abi, ci/runtime.lock pins $abi_pin" >&2
        exit 1
    fi
fi
echo "installed ${pkgs[*]} $version, ABI $abi_pin"
