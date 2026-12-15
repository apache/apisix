#!/usr/bin/env python3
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

"""Imports the test cases that jsonschema 0.9.13 is tested with:

- suite.json: drafts 4, 6 and 7 of JSON-Schema-Test-Suite, optional tests
  included, at the revision that jsonschema 0.9.13 pins as a submodule. A
  group that several drafts share is written once, with the list of drafts.
  Its license, MIT, is copied to LICENSE-JSON-Schema-Test-Suite.
- remotes.json: the schemas that the cases of the suite refer to, by their
  URI: each file of its remotes directory, as http://localhost:1234/<path>.
- extra.json: the JSON cases of jsonschema 0.9.13 itself, spec/extra/*.json.
  Some of them come from ljsonschema, which jsonschema forked, under the MIT
  license in LICENSE-ljsonschema.

Usage: import.py <JSON-Schema-Test-Suite checkout> <jsonschema checkout>

Both checkouts must be at the pinned revisions. The files keep the members of
objects in their order, and numbers as they are written.
"""

import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

SUITE_REVISION = "689d2f28182720d3778ca91c149f725a6ce73f71"
JSONSCHEMA_REVISION = "ea67dcdb8582554d7f065f709026e9487826475c"  # v0.9.13

dest = Path(__file__).resolve().parent


def revision(root):
    return subprocess.check_output(["git", "-C", root, "rev-parse", "HEAD"], text=True).strip()


def load(path):
    raw = path.read_text()
    assert "@float:" not in raw
    # Keep the text of each number, such as 1.0 or a huge exponent.
    return json.loads(raw, parse_float=lambda s: "@float:" + s)


def dump(groups, output):
    with output.open("w") as f:
        f.write("[\n")
        for i, group in enumerate(groups):
            line = json.dumps(group, ensure_ascii=True, separators=(",", ":"))
            line = re.sub(r'"@float:([^"]+)"', r"\1", line)
            f.write(line + (",\n" if i + 1 < len(groups) else "\n"))
        f.write("]\n")


def main():
    suite_root, jsonschema_root = Path(sys.argv[1]), Path(sys.argv[2])
    assert revision(suite_root) == SUITE_REVISION, "JSON-Schema-Test-Suite revision"
    assert revision(jsonschema_root) == JSONSCHEMA_REVISION, "jsonschema revision"

    groups, index = [], {}
    for draft in (4, 6, 7):
        tests = suite_root / "tests" / f"draft{draft}"
        paths = []
        for directory in (tests, tests / "optional", tests / "optional" / "format"):
            paths += sorted(directory.glob("*.json"))
        for path in paths:
            name = str(path.relative_to(tests))
            for group in load(path):
                key = (name, json.dumps(group, sort_keys=True))
                if key in index:
                    index[key]["drafts"].append(draft)
                else:
                    entry = {"file": name, "drafts": [draft], **group}
                    index[key] = entry
                    groups.append(entry)
    dump(groups, dest / "suite.json")
    remotes = suite_root / "remotes"
    dump(
        [
            {"uri": "http://localhost:1234/" + str(path.relative_to(remotes)), "schema": load(path)}
            for path in sorted(remotes.rglob("*.json"))
        ],
        dest / "remotes.json",
    )
    # The cases are under the MIT license of JSON-Schema-Test-Suite.
    shutil.copyfile(suite_root / "LICENSE", dest / "LICENSE-JSON-Schema-Test-Suite")

    extra = []
    for path in sorted((jsonschema_root / "spec" / "extra").glob("*.json")):
        for group in load(path):
            extra.append({"file": path.name, **group})
    dump(extra, dest / "extra.json")


if __name__ == "__main__":
    main()
