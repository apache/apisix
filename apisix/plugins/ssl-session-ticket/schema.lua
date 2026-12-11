--
-- Licensed to the Apache Software Foundation (ASF) under one or more
-- contributor license agreements.  See the NOTICE file distributed with
-- this work for additional information regarding copyright ownership.
-- The ASF licenses this file to You under the Apache License, Version 2.0
-- (the "License"); you may not use this file except in compliance with
-- the License.  You may obtain a copy of the License at
--
--     http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.
--

-- Schemas of the ssl-session-ticket plugin.

local MAX_KEYS = 256

return {
    max_keys = MAX_KEYS,

    -- the body of PUT /apisix/admin/plugin_metadata/ssl-session-ticket
    metadata = {
        type = "object",
        properties = {
            keys = {
                description = "the complete ordered set of keys, each the base64 of 80 "
                              .. "random bytes; the first one issues tickets",
                type = "array",
                maxItems = MAX_KEYS,
                items = {type = "string"},
            },
        },
        required = {"keys"},
        additionalProperties = false,
    },
}
