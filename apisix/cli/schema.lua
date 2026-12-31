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

local jsonschema = require("jsonschema")
local yaml = require("lyaml")
local nkeys = require("table.nkeys")
local ipairs = ipairs
local math_huge = math.huge
local pairs = pairs
local pcall = pcall
local require = require
local tonumber = tonumber
local type = type
local schema_def = require("apisix.schema_def")


local _M = {}
local etcd_schema = {
    type = "object",
    properties = {
        resync_delay = {
            type = "integer",
        },
        user = {
            type = "string",
        },
        password = {
            type = "string",
        },
        tls = {
            type = "object",
            properties = {
                cert = {
                    type = "string",
                },
                key = {
                    type = "string",
                },
            },
        },
        prefix = {
            type = "string",
        },
        host = {
            type = "array",
            items = {
                type = "string",
                pattern = [[^https?://]]
            },
            minItems = 1,
        },
        timeout = {
            type = "integer",
            default = 30,
            minimum = 1,
            description = "etcd connection timeout in seconds",
        },
    },
    required = {"prefix", "host"}
}

-- a keyring entry is used both as the AES key and as its IV, so only the two
-- key lengths AES-CBC accepts here are allowed: 16 bytes (AES-128) and 32
-- bytes (AES-256). Any other length would be dropped by
-- core.data_encryption.init_iv_tbl and silently leave the data unencrypted.
local keyring_key_schema = {
    type = "string",
    anyOf = {
        {minLength = 16, maxLength = 16},
        {minLength = 32, maxLength = 32},
    }
}

local config_schema = {
    type = "object",
    properties = {
        apisix = {
            properties = {
                lua_module_hook = {
                    pattern = "^[a-zA-Z._-]+$",
                },
                proxy_protocol = {
                    type = "object",
                    properties = {
                        listen_http_port = {
                            type = "integer",
                        },
                        listen_https_port = {
                            type = "integer",
                        },
                        enable_tcp_pp = {
                            type = "boolean",
                        },
                        enable_tcp_pp_to_upstream = {
                            type = "boolean",
                        },
                    }
                },
                proxy_cache = {
                    type = "object",
                    properties = {
                        zones = {
                            type = "array",
                            minItems = 1,
                            items = {
                                type = "object",
                                properties = {
                                    name = {
                                        type = "string",
                                    },
                                    memory_size = {
                                        type = "string",
                                    },
                                    disk_size = {
                                        type = "string",
                                    },
                                    disk_path = {
                                        type = "string",
                                    },
                                    cache_levels = {
                                        type = "string",
                                    },
                                },
                                oneOf = {
                                    {
                                        required = {"name", "memory_size"},
                                        maxProperties = 2,
                                    },
                                    {
                                        required = {"name", "memory_size", "disk_size",
                                            "disk_path", "cache_levels"},
                                    }
                                },
                            },
                            uniqueItems = true,
                        }
                    }
                },
                proxy_mode = {
                    type = "string",
                    enum = {"http", "stream", "http&stream"},
                },
                stream_proxy = {
                    type = "object",
                    properties = {
                        tcp = {
                            type = "array",
                            minItems = 1,
                            items = {
                                anyOf = {
                                    {
                                        type = "integer",
                                    },
                                    {
                                        type = "string",
                                    },
                                    {
                                        type = "object",
                                        properties = {
                                            addr = {
                                                anyOf = {
                                                    {
                                                        type = "integer",
                                                    },
                                                    {
                                                        type = "string",
                                                    },
                                                }
                                            },
                                            tls = {
                                                type = "boolean",
                                            },
                                            tls_passthrough = {
                                                type = "boolean",
                                            },
                                            proxy_protocol = {
                                                type = "boolean",
                                            },
                                            proxy_protocol_to_upstream = {
                                                type = "boolean",
                                            }
                                        },
                                        required = {"addr"}
                                    },
                                },
                            },
                            uniqueItems = true,
                        },
                        udp = {
                            type = "array",
                            minItems = 1,
                            items = {
                                anyOf = {
                                    {
                                        type = "integer",
                                    },
                                    {
                                        type = "string",
                                    },
                                },
                            },
                            uniqueItems = true,
                        },
                    }
                },
                dns_resolver = {
                    type = "array",
                    minItems = 1,
                    items = {
                        type = "string",
                    }
                },
                dns_resolver_valid = {
                    type = "integer",
                },
                enable_http2 = {
                    type = "boolean",
                    default = true
                },
                ssl = {
                    type = "object",
                    properties = {
                        -- no default: unset means the shared keys, see the
                        -- ssl-session-ticket plugin
                        ssl_session_tickets = {
                            type = "boolean",
                        },
                        ssl_trusted_certificate = {
                            type = "string",
                            default = "system"
                        },
                        listen = {
                            type = "array",
                            items = {
                                type = "object",
                                properties = {
                                    ip = {
                                        type = "string",
                                    },
                                    port = {
                                        type = "integer",
                                        minimum = 1,
                                        maximum = 65535
                                    },
                                    enable_http3 = {
                                        type = "boolean",
                                    },
                                    backlog = {
                                        type = "integer",
                                        minimum = 1,
                                        maximum = 2147483647,
                                    },
                                }
                            }
                        },
                    }
                },
                data_encryption = {
                    type = "object",
                    properties = {
                        keyring = {
                            anyOf = {
                                {
                                    type = "array",
                                    minItems = 1,
                                    items = keyring_key_schema
                                },
                                keyring_key_schema
                            }
                        },
                    }
                },
                disable_upstream_healthcheck = {
                    type = "boolean",
                    default = false,
                    description = "a global switch to disable upstream health checks",
                },
                trusted_addresses = {
                    type = "array",
                    minItems = 1,
                    items = {
                        anyOf = schema_def.ip_def,
                    },
                    uniqueItems = true
                },
                max_post_args_readable_size = {
                    type = "integer",
                    minimum = 0,
                    default = 64,
                    description = "cap (in MB) on the request body read for post_arg.* "
                                  .. "route matching; 0 disables the limit",
                },
                max_request_headers_readable = {
                    type = "integer",
                    minimum = 0,
                    default = 100,
                    description = "max number of request headers plugins can read; "
                                  .. "0 disables the limit",
                },
            }
        },
        nginx_config = {
            type = "object",
            properties = {
                envs = {
                    type = "array",
                    minItems = 1,
                    items = {
                        type = "string",
                        -- NUL can never be carried through the C environ and
                        -- other control chars (newline etc.) have no sane
                        -- config source; reject early with a clear error
                        pattern = [[\A[^\x00-\x1f]*\z]],
                    }
                },
                http = {
                    type = "object",
                    properties = {
                        access_log_if = {
                            type = "string",
                            minLength = 1,
                            -- disallow control chars, whitespace, and nginx
                            -- directive delimiters so the unquoted `if=`
                            -- parameter cannot split or inject directives;
                            -- require a `$` variable so a bare literal cannot
                            -- silently disable or bypass conditional logging
                            pattern = [[\A[^\x00-\x20\x7f;#"']*\$[^\x00-\x20\x7f;#"']*\z]],
                        },
                    },
                },
            },
        },
        http = {
            type = "object",
            properties = {
                custom_lua_shared_dict = {
                    type = "object",
                }
            }
        },
        etcd = etcd_schema,
        plugins = {
            type = "array",
            default = {},
            minItems = 0,
            items = {
                type = "string"
            }
        },
        stream_plugins = {
            type = "array",
            default = {},
            minItems = 0,
            items = {
                type = "string"
            }
        },
        wasm = {
            type = "object",
            properties = {
                plugins = {
                    type = "array",
                    minItems = 1,
                    items = {
                        type = "object",
                        properties = {
                            name = {
                                type = "string"
                            },
                            file = {
                                type = "string"
                            },
                            priority = {
                                type = "integer"
                            },
                            http_request_phase = {
                                enum = {"access", "rewrite"},
                                default = "access",
                            },
                        },
                        required = {"name", "file", "priority"}
                    }
                }
            }
        },
        deployment = {
            type = "object",
            properties = {
                role = {
                    enum = {"traditional", "control_plane", "data_plane", "standalone"},
                    default = "traditional"
                }
            },
        },
    },
    required = {"apisix", "deployment"},
}

local admin_schema = {
    type = "object",
    properties = {
        admin_key = {
            type = "array",
        },
        admin_listen = {
            properties = {
                listen = { type = "string" },
                port = { type = "integer" },
            },
            default = {
                listen = "0.0.0.0",
                port = 9180,
            }
        },
        https_admin = {
            type = "boolean",
        },
        admin_key_required = {
            type = "boolean",
        },
    },
    -- keep entry checks disabled when admin_key_required is false
    anyOf = {
        {
            properties = {
                admin_key_required = {enum = {false}},
            },
            required = {"admin_key_required"},
        },
        {
            properties = {
                admin_key = {
                    items = {
                        type = "object",
                        properties = {
                            key = {type = {"string", "null"}},
                            role = {enum = {"admin", "viewer"}},
                        },
                        required = {"role"},
                    },
                },
            },
        },
    },
}

local deployment_schema = {
    traditional = {
        properties = {
            etcd = etcd_schema,
            admin = admin_schema,
            role_traditional = {
                properties = {
                    config_provider = {
                        enum = {"etcd", "yaml"}
                    },
                },
                required = {"config_provider"}
            }
        },
        required = {"etcd"}
    },
    control_plane = {
        properties = {
            etcd = etcd_schema,
            admin = admin_schema,
            role_control_plane = {
                properties = {
                    config_provider = {
                        enum = {"etcd"}
                    },
                },
                required = {"config_provider"}
            },
        },
        required = {"etcd", "role_control_plane"}
    },
    data_plane = {
        properties = {
            etcd = etcd_schema,
            role_data_plane = {
                properties = {
                    config_provider = {
                        enum = {"etcd", "yaml", "json", "xds"}
                    },
                },
                required = {"config_provider"}
            },
        },
        required = {"role_data_plane"}
    }
}


local prometheus_bucket_fields = {
    "default_buckets",
    "llm_latency_buckets",
    "llm_prompt_tokens_buckets",
    "llm_completion_tokens_buckets",
    "ai_cache_embedding_latency_buckets",
}


-- The Prometheus client returns nil for an invalid histogram at worker init.
local function validate_buckets(buckets)
    if type(buckets) ~= "table" or nkeys(buckets) ~= #buckets then
        return false, "expected an array of bucket boundaries"
    end
    if #buckets > 254 then
        return false, "expected at most 254 bucket boundaries"
    end

    local previous = -math_huge
    for i = 1, #buckets do
        local value = buckets[i]
        if type(value) ~= "number" or not (previous < value and value < math_huge) then
            return false, "expected finite, strictly increasing numbers at index " .. i
        end
        previous = value
    end
    return true
end


-- The client also returns nil for a metric with an expiry outside this range.
local function validate_expire(expire)
    local value = tonumber(expire)
    if not value or not (value >= 0 and value <= 4294967296) then
        return false, "expected a number of seconds from 0 to 4294967296"
    end
    return true
end


function _M.validate(yaml_conf)
    local validator = jsonschema.generate_validator(config_schema)
    local ok, err = validator(yaml_conf)
    if not ok then
        return false, "failed to validate config: " .. err
    end

    local prometheus = yaml_conf.plugin_attr and yaml_conf.plugin_attr.prometheus
    if prometheus then
        for _, field in ipairs(prometheus_bucket_fields) do
            if prometheus[field] ~= nil then
                local ok, err = validate_buckets(prometheus[field])
                if not ok then
                    return false, "invalid plugin_attr.prometheus." .. field .. ": " .. err
                end
            end
        end

        if type(prometheus.metrics) == "table" then
            for name, metric in pairs(prometheus.metrics) do
                if type(metric) == "table" and metric.expire ~= nil then
                    local ok, err = validate_expire(metric.expire)
                    if not ok then
                        return false, "invalid plugin_attr.prometheus.metrics." .. name
                                      .. ".expire: " .. err
                    end
                end
            end
        end
    end

    if yaml_conf.discovery then
        for kind, conf in pairs(yaml_conf.discovery) do
            local ok, schema = pcall(require, "apisix.discovery." .. kind .. ".schema")
            if ok then
                local validator = jsonschema.generate_validator(schema)
                local ok, err = validator(conf)
                if not ok then
                    return false, "invalid discovery " .. kind .. " configuration: " .. err
                end
            end
        end
    end

    local role = yaml_conf.deployment.role
    local validator = jsonschema.generate_validator(deployment_schema[role], {
        null = yaml.null,
    })
    local ok, err = validator(yaml_conf.deployment)
    if not ok then
        return false, "invalid deployment " .. role .. " configuration: " .. err
    end

    return true
end


return _M
