---
title: APISIX v4 and apisix-runtime
---

<!--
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
-->

This document describes how APISIX v4 is built on apisix-runtime 2.x. It covers:

- which code belongs in this repository and which in the runtime;
- the build contract between them;
- how to make a change that spans both.

Read it before you change `rust/`, `ci/runtime.lock`, or anything else that depends on the runtime.

## Overview

APISIX v4 adds a Rust data plane. The Rust code lives in the `rust/` workspace of this repository and is built into one nginx dynamic module, `ngx_http_apisix_rs_module.so`. The Lua code stays in this repository as before.

Rust is the lower layer: it owns the request entry and provides the capabilities. Lua is the upper layer, where plugins and applications are written on top of those capabilities.

apisix-runtime is the OpenResty-based runtime that APISIX runs on. It contains nginx, ngx_lua and lua-resty-core with their patches, apisix-nginx-module, OpenSSL, LuaJIT and the other C dependencies. API7 maintains it in two repositories and releases it independently of APISIX:

- [api7/apisix-nginx-module](https://github.com/api7/apisix-nginx-module) holds the patches and the C modules.
- [api7/apisix-build-tools](https://github.com/api7/apisix-build-tools) holds the recipe that builds and packages the runtime.

APISIX 3.x uses apisix-runtime 1.x. APISIX v4 uses apisix-runtime 2.x together with apisix-runtime-dev 2.x. apisix-runtime-dev contains the headers and build metadata of one apisix-runtime build; dynamic modules are compiled against it. Its version always equals the version of the runtime it describes.

| Component | Repository | Output |
|---|---|---|
| Patches to nginx, ngx_lua and lua-resty-core; apisix-nginx-module | api7/apisix-nginx-module, branch `2.x` | Compiled into apisix-runtime |
| The recipe for OpenResty, OpenSSL, LuaJIT, PCRE2 and the static C modules | api7/apisix-build-tools, branch `runtime-2.x` | The apisix-runtime and apisix-runtime-dev packages |
| The Rust workspace, including its C shim | This repository, `rust/` | `ngx_http_apisix_rs_module.so` |
| The Lua core, plugins and CLI | This repository | Lua sources |

This repository never compiles OpenResty. Its CI installs a released apisix-runtime and apisix-runtime-dev, pinned in `ci/runtime.lock`, and builds the module against them. It runs the tests on the debug build of the same release.

## Where code belongs

The boundary depends on whether code must be compiled into the nginx binary, not on the language it is written in:

1. Code that must be compiled into the nginx binary belongs to apisix-runtime. This includes patches to nginx, ngx_lua and lua-resty-core, static C modules, and the libraries they need.
2. Code that can be compiled into `ngx_http_apisix_rs_module.so` belongs to this repository, even if it is C. An example is the C shim in `rust/module/src/shim.c`.
3. A runtime patch should only add a generic hook: an entry point, and a function to register a handler for it. What runs in the hook, such as scheduling within a phase, business logic and native plugins, is written in Rust in this repository.
4. A process has at most one Tokio runtime, and it belongs to `ngx_http_apisix_rs_module.so`. The runtime starts after a worker or helper process has been forked. The master process does not start threads.
5. New v4 features go into the module rather than the runtime whenever possible. For example, routing and upstream selection are implemented in the module, not in a runtime patch.

Small runtime patches keep cross-repository changes rare, and keep the interfaces reviewable in this repository.

## apisix-runtime-dev

### What the module may depend on

| Layer | Contents | Rule |
|---|---|---|
| T0: build contract | <ul><li>The nginx headers (core, event, os, http, stream) after patching and configure.</li><li>From `objs/`: `ngx_auto_config.h`, `ngx_auto_headers.h`, `ngx_apisix_abi.h`, and a reduced `Makefile`.</li><li>The OpenSSL, PCRE2, zlib and LuaJIT headers that the nginx headers include.</li></ul> | May be used. A change alters the ABI fingerprint. The module has to be rebuilt, but its source does not have to change. |
| T1: public APIs | `ngx_http_lua_api.h` of ngx_lua. Later also `ngx_http_apisix_api.h`, the versioned public API that apisix-runtime adds: hooks for the v4 patches and apisix-nginx-module, and a function to run Lua callbacks (see [Rules for the Rust code](#rules-for-the-rust-code) and [Planned work](#planned-work)). | May be used. Changes only add to the API; an incompatible change bumps the API version macro. |
| T2: internals | <ul><li>All other ngx_lua headers: the request context, configuration structures, the shared dict node layout, and so on.</li><li>The `ngx_http_lua_ffi_*` functions, the private ABI between ngx_lua and lua-resty-core.</li><li>ngx_devel_kit.</li><li>The internals of ngx_http_ffi_client and apisix-nginx-module.</li></ul> | Not shipped in apisix-runtime-dev, so the module cannot use them. |

Internal structures carry no version. If this repository depended on them, an OpenResty upgrade could require source changes here, and the runtime could no longer be released on its own.

### Layout

apisix-runtime-dev is installed to `/usr/local/openresty/dev`:

```text
/usr/local/openresty/dev/
├── nginx/
│   ├── src/{core,event,os,http,stream}/  # patched nginx headers
│   └── objs/
│       ├── Makefile                      # only CFLAGS and ALL_INCS, with paths inside dev/
│       ├── ngx_auto_config.h
│       ├── ngx_auto_headers.h
│       └── ngx_apisix_abi.h              # the ABI fingerprint
├── modules/ngx_lua/api/ngx_http_lua_api.h
├── deps/include/                         # OpenSSL, PCRE2, zlib and LuaJIT headers
├── build-manifest.json                   # version, fingerprint, target, nginx signature, sources
├── abi-inputs.txt                        # what the fingerprint was computed from
├── env.sh
└── LICENSES/
```

The tree still works after it is moved to another directory. [nginx-sys](https://crates.io/crates/nginx-sys) finds it through `NGINX_BUILD_DIR=<dev>/nginx/objs`. It reads the include paths and definitions from `objs/Makefile`, and takes the module signature from the headers. `env.sh` exports `NGINX_BUILD_DIR`, `APISIX_RUNTIME_DEV_ROOT`, `APISIX_RUNTIME_VERSION` and `APISIX_RUNTIME_ABI`.

### ABI fingerprint

When nginx loads a dynamic module, it checks only two things: `nginx_version`, and the `NGX_MODULE_SIGNATURE` string. The signature describes the platform and a few build features. It does not change when a patch changes the layout of a structure. So a module built against other headers would still load, and then read fields at the wrong offsets.

apisix-runtime 2.x closes that gap:

- After configure and before make, the recipe computes a SHA-256 fingerprint over:
  - the T0 and T1 headers, including the generated `objs` headers;
  - the configure arguments and the compile definitions;
  - the target architecture and glibc version;
  - the ABI major versions of OpenSSL, LuaJIT and PCRE.

  The contents of the OpenSSL, PCRE2, zlib and LuaJIT headers are not hashed, so a patch release of OpenSSL does not change the fingerprint.
- The fingerprint is written to `objs/ngx_apisix_abi.h`. A patch in apisix-nginx-module `2.x` appends it to `NGX_MODULE_SIGNATURE` as `,apisix-abi:<fingerprint>`.
- nginx-sys takes the signature from the same headers, so a module built against apisix-runtime-dev carries the fingerprint of that runtime build. nginx refuses a module with any other fingerprint, or with none, at `nginx -t` or at startup, with the error `module "..." is not binary compatible`.
- `require("apisix.rs")` returns two fields: `version`, the version of the module, and `abi`, the fingerprint it was built against.

The fingerprint differs per architecture, so `ci/runtime.lock` pins one for each architecture.

## Pinning the runtime

Each release also has a debug build, apisix-runtime-debug and apisix-runtime-debug-dev. It has the same modules, but nginx is built with `--with-debug` and `-DNGX_LUA_USE_ASSERT`, so it also writes the debug logs of nginx and its C modules, and checks the assertions of ngx_lua. The configure arguments are part of the fingerprint, so the debug build has its own: a module built against apisix-runtime-dev cannot be loaded into the nginx of apisix-runtime-debug, and the other way round. Both builds install to `/usr/local/openresty`, so only one of them can be installed.

`ci/runtime.lock` pins the apisix-runtime release that this repository uses:

```shell
APISIX_RUNTIME_2_VERSION=2.0.0-alpha.1
APISIX_RUNTIME_2_ABI_AMD64=<fingerprint>
APISIX_RUNTIME_2_DEB_SHA256_AMD64=<SHA-256 of the apisix-runtime package>
APISIX_RUNTIME_2_DEV_DEB_SHA256_AMD64=<SHA-256 of the apisix-runtime-dev package>
APISIX_RUNTIME_2_ABI_ARM64=<fingerprint>
APISIX_RUNTIME_2_DEB_SHA256_ARM64=<SHA-256 of the apisix-runtime package>
APISIX_RUNTIME_2_DEV_DEB_SHA256_ARM64=<SHA-256 of the apisix-runtime-dev package>

APISIX_RUNTIME_2_DEBUG_ABI_AMD64=<fingerprint of the debug build>
APISIX_RUNTIME_2_DEBUG_DEB_SHA256_AMD64=<SHA-256 of the apisix-runtime-debug package>
APISIX_RUNTIME_2_DEBUG_DEV_DEB_SHA256_AMD64=<SHA-256 of the apisix-runtime-debug-dev package>
APISIX_RUNTIME_2_DEBUG_ABI_ARM64=<fingerprint of the debug build>
APISIX_RUNTIME_2_DEBUG_DEB_SHA256_ARM64=<SHA-256 of the apisix-runtime-debug package>
APISIX_RUNTIME_2_DEBUG_DEV_DEB_SHA256_ARM64=<SHA-256 of the apisix-runtime-debug-dev package>

APISIX_RUNTIME_2_EL8_ABI_AMD64=<fingerprint of the el8 package>
APISIX_RUNTIME_2_EL8_RPM_SHA256_AMD64=<SHA-256 of the apisix-runtime el8 package>
APISIX_RUNTIME_2_EL8_ABI_ARM64=<fingerprint of the el8 package>
APISIX_RUNTIME_2_EL8_RPM_SHA256_ARM64=<SHA-256 of the apisix-runtime el8 package>
APISIX_RUNTIME_2_EL9_ABI_AMD64=<fingerprint of the el9 package>
APISIX_RUNTIME_2_EL9_RPM_SHA256_AMD64=<SHA-256 of the apisix-runtime el9 package>
APISIX_RUNTIME_2_EL9_ABI_ARM64=<fingerprint of the el9 package>
APISIX_RUNTIME_2_EL9_RPM_SHA256_ARM64=<SHA-256 of the apisix-runtime el9 package>
```

`ci/linux-install-runtime-2.sh` reads it, and then:

1. downloads the packages named as arguments, of that release and for the current architecture. With no argument, it downloads apisix-runtime and apisix-runtime-dev;
2. verifies their SHA-256 and installs them;
3. fails if the installed nginx is not that version, or if its module signature or an installed -dev package has a different fingerprint than the one pinned for that build.

On Debian and Ubuntu it installs the `.deb` packages, which are built on Debian bookworm. On RHEL 8 and 9, and the distributions rebuilt from them, it installs the `.rpm` of apisix-runtime built for that major version, which has its own fingerprint; the other packages are not pinned as `.rpm`. It stops on any other distribution.

The `Rust Module` workflow runs it with no argument, and builds the module against apisix-runtime-dev. `make deps` runs `./ci/linux-install-runtime-2.sh apisix-runtime`, through `utils/install-dependencies.sh`, when the installed runtime is not the pinned version. The Lua test suite runs on the debug build, and loads the module, so the module is built against apisix-runtime-debug-dev for it: `ci/linux-install-openresty.sh` runs `./ci/linux-install-runtime-2.sh apisix-runtime-debug apisix-runtime-debug-dev`.

Releases are published on [the releases page of api7/apisix-build-tools](https://github.com/api7/apisix-build-tools/releases), with tags such as `apisix-runtime/2.0.0-alpha.1`:

- The packages of a pre-release are versioned `2.0.0~alpha.1`, so that deb and rpm sort it before `2.0.0`.
- GitHub shows the `~` as `.` in asset names, for example `apisix-runtime-dev_2.0.0.alpha.1-0.debianbookworm-slim_amd64.deb`.
- apisix-runtime-dev depends on exactly the same apisix-runtime version.
- Pre-releases are kept for about a month. The newest pre-release, and the one pinned on `apisix-v4-dev`, are never deleted.

To move to another release:

1. Download the eight `.deb` files of the release: apisix-runtime, apisix-runtime-dev, apisix-runtime-debug and apisix-runtime-debug-dev, for amd64 and arm64. Download the four `.rpm` files of apisix-runtime too, for el8 and el9 on x86_64 and aarch64. Compute their SHA-256.
2. Read the fingerprint of each apisix-runtime-dev and apisix-runtime-debug-dev package, and that of each `.rpm` from its nginx:

   ```shell
   dpkg-deb --fsys-tarfile apisix-runtime-dev_<version>-0.debianbookworm-slim_amd64.deb \
       | tar -xO ./usr/local/openresty/dev/build-manifest.json | jq -r .abi_fingerprint
   rpm2cpio apisix-runtime-<version>-0.el8.x86_64.rpm \
       | cpio -i --quiet --to-stdout ./usr/local/openresty/nginx/sbin/nginx \
       | grep -aoE 'apisix-abi:[0-9a-f]+' | sort -u | cut -d: -f2
   ```

3. Update `ci/runtime.lock`. Every workflow that installs the runtime runs on a pull request that changes it, `Rust Module` and `Docker Standalone Test` included.

## CI

`apisix-v4-dev` runs the CI workflows of `master`, so that the existing tests keep checking the v4 changes, including the move to apisix-runtime 2.x. The tests load the Rust module.

- `CI` (the Lua test suite), `CLI Test`, `CI Kubernetes`, `CI Tars` and `Code Lint` install apisix-runtime-debug 2.x and apisix-runtime-debug-dev with `ci/linux-install-openresty.sh`. All of them but `Code Lint` then build the module with `make rust-module`.
- `CI Redhat UBI - Daily` is disabled in the repository settings, so it runs for neither `master` nor `apisix-v4-dev`. It still builds apisix-runtime 1.x from source.
- `Source Code Install` installs APISIX with `make deps`, on Ubuntu and on UBI 8. `make deps` installs the apisix-runtime package of the release pinned in `ci/runtime.lock`, the `.deb` or the el8 `.rpm`. On Ubuntu, the workflow then installs apisix-runtime-dev and builds the module. apisix-runtime-dev is not pinned as `.rpm`, so on UBI 8 it sets `apisix.enable_rust_module` to `false`. The Docker images are built with `make deps` too, and build the module with a Rust toolchain and apisix-runtime-dev that do not go into the image, so ``Build and Push `apisix:dev` to DockerHub on Commit`` and `Docker Standalone Test`, which test them, run on 2.x. `Docker Standalone Test` also runs when `ci/runtime.lock`, `ci/linux-install-runtime-2.sh` or `utils/install-dependencies.sh` changes.
- `.requirements` still names apisix-runtime 1.x. Only the builds of the runtime from source use it: that of `CI Redhat UBI - Daily`, and the Tongsuo and FIPS builds of `ci/linux-install-openresty.sh`, which no enabled workflow runs.
- `Rust Module` builds the module against apisix-runtime-dev and checks it.
- The other workflows, such as `License checker`, `Doc Lint` and `Link Checker`, do not use the runtime.

APISIX v4 removes five 3.x features ([#14349](https://github.com/apache/apisix/issues/14349)). Their tests keep running on `apisix-v4-dev` until the features are removed, except those of wasm:

- apisix-runtime 2.x has no wasm-nginx-module. `t/APISIX.pm` adds the wasm directives and variables only when nginx has that module, and the tests in `t/wasm` skip themselves without it.
- The `CI` workflow still builds the Go code in `t/wasm` with TinyGo, and `t/cli/test_wasm.sh` still checks the `nginx.conf` that the CLI generates for wasm plugins.
- These tests, the TinyGo step and the wasm support will be deleted when `apisix-v4-dev` is merged into `master`.

## Building the module

On Debian or Ubuntu, with a Rust toolchain, a C compiler and libclang:

```shell
./ci/linux-install-runtime-2.sh  # installs apisix-runtime and apisix-runtime-dev, using sudo
make rust-module                 # builds rust/target/release/ngx_http_apisix_rs_module.so, and installs it into modules/
./ci/rust-module-check.sh        # checks the module, then loads it into nginx
```

`make rust-module` builds against `/usr/local/openresty/dev`, or against the directory in `APISIX_RUNTIME_DEV` if it is set.

APISIX loads the module unless `apisix.enable_rust_module` is `false` in `config.yaml`: the CLI adds a `load_module` directive for `modules/ngx_http_apisix_rs_module.so` in the APISIX home to `nginx.conf`, and stops with an error if the file is missing. `make install` installs it into `/usr/local/apisix/modules`. With the module:

- apisix-expr evaluates the `vars` of routes and the `_meta.filter` of plugins, and the Admin API rejects a rule that it does not support.
- apisix-jsonschema compiles JSON Schemas and validates values against them, for `core.schema`, which checks resources, plugin configurations and the schemas that plugins such as request-validation take from their configuration, for `apisix.debug` and openid-connect, and for oas-validator, whose library, lua-resty-openapi-validator, gets it in the place of jsonschema. `core.schema.check` skips the checks of a string that is a secret reference, `$secret://` or `$env://`, which is resolved after the configuration is validated; `core.schema.check_data`, with which plugins check request data, such as the bodies and headers that request-validation checks, does not. It follows JSON Schema for the numeric keywords and `$ref`, and otherwise gives the results, the messages and the defaults of the jsonschema library, 0.9.13, that it replaces. A schema with a pattern that it does not support, such as one with a lookaround assertion, is invalid. jsonschema reads properties through the `__index` metamethod of a table, as the request headers that the `header_schema` of request-validation checks need, so Lua also passes what `__index` gives for the properties that the schema reads; a schema with a table that has an `__index` metamethod is invalid.

  Each validation copies the value from its Lua tables into Rust, while jsonschema validated the tables in place, with code that LuaJIT compiles. A route takes about 4 µs to validate instead of 0.8 µs, and a request body of 1 KB that request-validation checks about 7.5 µs instead of 1.6 µs. The copy goes away when Rust holds the configurations and the request data; see [Planned work](#planned-work).

With `enable_rust_module: false`, nginx does not load the module, and lua-resty-expr and the jsonschema library do this work. The CLI validates `config.yaml` with the jsonschema library either way, because it runs outside nginx. `t/APISIX.pm` loads `modules/ngx_http_apisix_rs_module.so`, or the file in `APISIX_RS_MODULE` if it is set, so the Lua tests need the module built against the -dev package of the installed runtime.

The Rust libraries keep the behavior of the Lua libraries that they replace, except where apisix-jsonschema follows JSON Schema, and their tests check it:

- apisix-expr and apisix-jsonschema each translate the PCRE patterns that they match, as `ngx.re` reads them, for the `regex` crate, which runs in linear time. A pattern that needs backtracking, such as one with a lookaround assertion or a back reference, is refused.
- `rust/expr/tests` compares apisix-expr with the results of lua-resty-expr.
- `rust/jsonschema/tests` runs the cases of the [JSON Schema Test Suite](https://github.com/json-schema-org/JSON-Schema-Test-Suite) that jsonschema runs, with the remote schemas that they refer to, and checks each against the suite, except those listed where APISIX keeps the behavior of jsonschema, such as an empty table that is both an empty object and an empty array. Where jsonschema gives the same result, the message and the defaults must be its own. It also runs the cases of jsonschema itself, cases for the behaviors that APISIX depends on, and cases for the numeric keywords and `$ref`. `rust/jsonschema/tests/parity/generate.lua` records what jsonschema gives for each case: run it with `resty` after changing a case. `rust/jsonschema/tests/suite/import.py` updates the cases taken from the two repositories.
- `t/core/schema-parity.t` validates generated configurations against the schemas of all plugins and resources with both engines, and compares the results, the messages and the defaults.

nginx-sys regenerates its bindings only when one of its environment variables, such as `NGINX_BUILD_DIR`, changes, or when `objs/Makefile` or `objs/ngx_auto_config.h` gets a newer mtime. Installing another apisix-runtime-dev in the same place, such as apisix-runtime-debug-dev in place of apisix-runtime-dev, does neither: dpkg gives each file the build time of the package. A module built with stale bindings still carries the old fingerprint, so nginx refuses to load it. So `make rust-module` writes the fingerprint that it builds against to `rust/target/apisix-runtime-dev.abi`. When the installed apisix-runtime-dev has another fingerprint, it first runs `cargo clean -p nginx-sys` for the dev and release profiles, and cargo then regenerates the bindings and rebuilds the crates that use them. With the same fingerprint, the build stays incremental. `cargo build` and `cargo test` do not check the fingerprint, so after installing another apisix-runtime-dev, run `make rust-module` before them.

`ci/rust-module-check.sh` verifies that:

- the module exports only its module symbols and `apisix_rs_*` functions;
- the module does not link OpenSSL;
- `openssl-sys` is not in the dependency graph;
- the nginx of the installed runtime loads the module;
- `require("apisix.rs")` reports the fingerprint of the installed apisix-runtime-dev.

### Changing the runtime

A change that needs a new patch or a change to a C module starts in the runtime repositories:

1. **Make the change.** Change api7/apisix-nginx-module on `2.x`, or the recipe in api7/apisix-build-tools on `runtime-2.x`.

   To try it locally, build the runtime with `build-apisix-runtime-2.sh` from apisix-build-tools. It builds a source from a local checkout when `<NAME>_SRC` is set, for example `APISIX_NGINX_MODULE_SRC=$HOME/apisix-nginx-module`. It installs the runtime to `/usr/local/openresty`, and apisix-runtime-dev to `/usr/local/openresty/dev`, so `make rust-module` picks the result up.
2. **Merge it there, then publish a pre-release.** apisix-build-tools pins apisix-nginx-module by commit in `runtime-2/sources.lock`.
3. **Update this repository.** Update `ci/runtime.lock` here, in the same pull request as any Rust change that needs the new runtime.

When the installed apisix-runtime-dev has a new fingerprint, `make rust-module` regenerates the bindings, as described in [Building the module](#building-the-module).

## Rules for the Rust code

- **Dependencies.** Use only T0 and T1. apisix-runtime-dev does not ship T2.
- **Shared state.**
  - Rust keeps its state in shared memory zones that it allocates itself.
  - To read a Lua shared dict, use `ngx_http_lua_find_zone` and `ngx_http_lua_shared_dict_get`.
  - To write to one, add a public function to ngx_lua through a runtime patch, and propose it upstream.
- **Request entry.**
  - The module registers its own handlers for the phases it drives, through the standard nginx module API, and becomes the entry for those phases. The v4 configuration template drives them with `apisix_rs_*` directives instead of `*_by_lua` entry points.
  - The module never replaces or wraps the phase handlers of other modules, ngx_lua included.
  - Where nginx has no suitable hook, for example for a new response phase, a runtime patch adds a minimal hook and a function to register a handler for it, declared in `ngx_http_apisix_api.h`.
  - The order relative to other modules is fixed through the module order, and a test checks it.
  - A request whose plugins are all native never enters Lua. `*_by_lua` directives in user configuration snippets keep working, outside the APISIX request pipeline.
- **Layering: Rust below, Lua above.** Calls go in both directions, but they always follow the layering:
  - **Lua calls Rust to use capabilities.** Plugins and applications reach lower-level capabilities through the SDK, which Rust implements. When Lua needs a new lower-level capability, Rust provides it.
  - **Rust calls Lua only to run plugin callbacks**, the way a framework calls its plugins. Phase scheduling, routing, upstream selection and native plugins run in Rust. Lua plugins are callbacks that the Rust core calls in order, and they can still yield. Rust never relies on Lua code for a capability of its own.
- **How Lua calls Rust.**
  - Through the LuaJIT FFI, using the exported `apisix_rs_*` functions and passing the request from `resty.core.base.get_request()`. Functions called on every request use the FFI, which LuaJIT compiles, rather than the Lua C API, which it does not. The Lua C API is fine during initialization.
  - When a call has to wait for asynchronous work, the Lua coroutine yields, and Rust resumes it with `ngx_http_lua_get_cur_co_ctx`, `ngx_http_lua_set_co_ctx_cleanup` and `ngx_http_lua_co_ctx_resume_helper` from `ngx_http_lua_api.h`.
- **How Rust runs plugin callbacks.** Only through the function that the runtime adds to ngx_lua for this, declared in `ngx_http_apisix_api.h`. It runs a Lua function for a request as a coroutine that can yield, and tells the module when the function has finished. Rust never touches the coroutine or context structures of ngx_lua.
- **Outbound HTTP** from Rust uses Tokio and hyper by default. Whether native log delivery uses ngx_http_ffi_client instead is decided when it is built, after a benchmark (see the [v4 improvement plan](https://github.com/apache/apisix/pull/14300)). The 3.x Lua plugins that use ngx_http_ffi_client keep doing so.
- **apisix-nginx-module and the v4 patches.**
  - Reach them through `ngx_http_apisix_api.h`, once it exists, rather than by reading the fields that the patches add.
  - A field that has to be read directly is part of T0, so the fingerprint covers it.
- **ngx_devel_kit** is not used.
- **TLS.**
  - nginx and Lua use the OpenSSL of the runtime.
  - Rust uses rustls with its default crypto provider, aws-lc-rs.
  - The module must not link libssl or libcrypto, and `openssl-sys` must not enter the dependency graph, including through a vendored OpenSSL.
  - Outbound TLS in Rust should use the same CA certificates, TLS versions and cipher settings as nginx.
- **Exported symbols.** The module exports only `ngx_modules`, `ngx_module_names`, `ngx_module_order`, `ngx_http_apisix_rs_module` and the `apisix_rs_*` functions.
- **WASM.** APISIX v4 does not include wasm-nginx-module. If WASM is needed, it can run inside the module, for example with wasmtime.

## Releases and security fixes

| Change in the runtime | What to do | Does APISIX need a new release? |
|---|---|---|
| An OpenSSL fix, or a backported nginx fix, that changes neither `nginx_version` nor the fingerprint | Release only the runtime. | No |
| `nginx_version` or the fingerprint changes, but the module builds without source changes | Rebuild the module from the released APISIX source against the new apisix-runtime-dev, and ship both together. | No |
| The module source has to change, because of a T0 API change or an incompatible T1 change | Change the source. | Yes |
| A vulnerability in a Rust dependency, such as tokio, hyper, rustls or aws-lc-rs | Update `rust/Cargo.lock`. | Yes |

To upgrade the module on a running instance, restart nginx or upgrade the binary with `USR2`. If the `.so` file is replaced and nginx is only reloaded, the old module keeps running.

The v4 release notes should cover these user-visible changes:

- Third-party dynamic modules must be rebuilt against apisix-runtime-dev.
- WASM plugins are not available.
- Modules removed from the runtime can no longer be used in custom configuration snippets. The list is in [api7/apisix-build-tools#515](https://github.com/api7/apisix-build-tools/pull/515).
- APISIX loads ngx_http_apisix_rs_module by default. An installation from source has to build it with `make rust-module`, or set `apisix.enable_rust_module` to `false`.
- With the module, apisix-expr evaluates the `vars` of routes and the `_meta.filter` of plugins. It does not support some regexes that lua-resty-expr accepts through PCRE, such as those with lookaround assertions or back references: the Admin API rejects them, and a route synced with one is not loaded.
- With the module, apisix-jsonschema validates values against JSON Schemas. A schema with a pattern that it does not support, such as one with a lookaround assertion or a back reference, is invalid, and so is one with a pattern that PCRE rejects, which the jsonschema library accepted and never matched. So the Admin API rejects a user schema with such a pattern, such as the `body_schema` of request-validation, a route synced with one is not loaded, and openapi-to-mcp fails the calls of a tool whose input schema has one. oas-validator compiles the schemas of an OpenAPI spec when it first validates a request, and lua-resty-openapi-validator skips a schema that does not compile, so such a schema fails every request that it checks, with the reason. A schema with a table that has an `__index` metamethod is invalid too. Validation also goes at most 250 levels deep, so a value nested deeper under a recursive schema fails.
- With the module, the numeric keywords and `$ref` of a JSON Schema follow JSON Schema. A schema in which `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum` or `multipleOf` is not a number, `multipleOf` is not above 0, or `minLength`, `maxLength`, `minItems`, `maxItems`, `minProperties` or `maxProperties` is not a non-negative integer is invalid; the jsonschema library accepted numbers given as strings, and fractions. Values are compared exactly with bounds and with the numbers of `enum`, where jsonschema kept 14 significant digits of them, and a number is a multiple of `multipleOf` when their quotient, as decimal numbers, is an integer. `$ref` is resolved against the base URI that `$id` sets, and its JSON pointer takes the index of an item in an array and the name of a member in an object.
- Validation copies each value from Lua into Rust, so the plugins that validate request data, such as request-validation, spend a few more microseconds on each request: about 7.5 µs instead of 1.6 µs for a body of 1 KB.

## Branches

| Repository | v4 branch | Later |
|---|---|---|
| apache/apisix | `apisix-v4-dev` | |
| api7/apisix-build-tools | `runtime-2.x` | Merged into `master` at the v4 release, next to the 1.x recipe. |
| api7/apisix-nginx-module | `2.x` | `main` switches to 2.x at the v4 beta. |

`apisix-v4-dev` starts from the 3.21.0 release, the baseline that v4 keeps parity with. It does not follow `master`: commits made on `master` after 3.21.0 are not merged into it as they land, and the branch is synced only after a new APISIX release is published, up to that release. Until then, the CI of `apisix-v4-dev` runs the tests of 3.21.0 and of the v4 changes; the tests added on `master` after 3.21.0 come in with the next sync.

## Planned work

- **Public APIs for the Rust core.** The core request pipeline depends on them, so they come first. In apisix-nginx-module `2.x`, provide `ngx_http_apisix_api.h` with:
  - the ngx_lua function that runs a Lua callback for a request as a coroutine that can yield, and tells the module when it has finished. It is worth proposing to OpenResty upstream;
  - hooks and registration functions for the phases that nginx does not expose, such as the response phase.
- **Automation.**
  - Publish an apisix-runtime pre-release for every merge into `runtime-2.x`, and open a pull request here that updates `ci/runtime.lock`.
  - In every apisix-build-tools pull request, build this repository's module and run smoke tests. Label the ABI impact of the change as `none`, `rebuild` or `api`.
  - Rebuild the runtime from source every night, to check that the build is reproducible.
- **Local development.** A `make dev` target that:
  - fetches the pinned apisix-runtime-dev into a cache directory;
  - rebuilds it from local runtime sources when C code changes, without overwriting the installed tree.
- **Rust dependency checks** with cargo-deny and cargo-audit.
- **Validation without copies.** apisix-jsonschema validates a copy of each Lua value. Once Rust holds the configurations and the request data, it validates them where they are, and the copy, with its cost for each request, goes away.
- **Package repositories.** Before the v4 release, decide whether the apisix-runtime 2.x packages are published to the same package repositories as 1.x. If they are, a host that installed only apisix-runtime would be upgraded to 2.x.
