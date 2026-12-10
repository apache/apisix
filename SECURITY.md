<!--
  Licensed to the Apache Software Foundation (ASF) under one
  or more contributor license agreements.  See the NOTICE file
  distributed with this work for additional information
  regarding copyright ownership.  The ASF licenses this file
  to you under the Apache License, Version 2.0 (the
  "License"); you may not use this file except in compliance
  with the License.  You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

  Unless required by applicable law or agreed to in writing,
  software distributed under the License is distributed on an
  "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
  KIND, either express or implied.  See the License for the
  specific language governing permissions and limitations
  under the License.
-->

# Security Policy

Apache APISIX follows the [Apache Software Foundation vulnerability-disclosure policy](https://www.apache.org/security/).

## Reporting a Vulnerability

Please report undisclosed security vulnerabilities privately to the ASF Security Team at [security@apache.org](mailto:security@apache.org) before disclosing them in any public forum, including GitHub issues, pull requests, mailing lists, or chat channels.

Send one plain-text, unencrypted email per vulnerability and include:

- The affected project (`Apache APISIX` or `Apache APISIX Ingress Controller`) and version
- The deployment mode and any required route, plugin, or gateway configuration
- A clear description of the impact and steps or proof-of-concept to reproduce

## Scope and Threat Model

Active security-triage scope covers `apache/apisix` and `apache/apisix-ingress-controller` (`apache/apisix-dashboard` is outside current scan scope per PMC decision).

Consult [`docs/en/latest/security-threat-model.md`](docs/en/latest/security-threat-model.md) ([published threat model](https://apisix.apache.org/docs/apisix/security-threat-model/)) before submitting a report. Maintainers and automated security tooling use that document to determine trusted caller roles, in-scope security properties, out-of-scope behaviors, and triage dispositions.

## Security Advisories and Patch Policy

- **Published Advisories**: Official CVE advisories for Apache APISIX are indexed at <https://security.apache.org/projects/apisix/>, including affected version ranges, CVE and OSV JSON records, and links to announcement threads on `lists.apache.org`.
- **Supported Releases**: Apache APISIX does not currently designate an active long-term support (LTS) release line. Security fixes are delivered in new releases on the latest release series.

## Verifying Releases

Official Apache APISIX source releases are signed with OpenPGP detached signatures (`.asc`) and accompanied by SHA-512 checksums (`.sha512`). Download the project `KEYS` file from <https://downloads.apache.org/apisix/KEYS> and follow the verification steps on <https://apisix.apache.org/downloads/>.
