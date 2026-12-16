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
local config_local = require("apisix.core.config_local")
local core_etcd    = require("apisix.core.etcd")
local etcd         = require("resty.etcd")
local assert       = assert
local tonumber     = tonumber


local _M = {}


-- Fixtures may need to store data that the Admin API would reject.
function _M.new()
    local conf, err = config_local.local_conf()
    if not conf then
        return nil, nil, err
    end

    local opts, prefix = core_etcd.client_options(conf)
    local cli, err = etcd.new(opts)
    if not cli then
        return nil, nil, err
    end
    return cli, prefix
end


local function write(method, key, ...)
    local cli, prefix, err = _M.new()
    if not cli then
        return nil, err
    end

    local res, err = cli[method](cli, prefix .. key, ...)
    if cli.close then
        cli:close()
    end
    if not res then
        return nil, err
    end
    if res.body.error then
        return nil, res.body.error
    end
    if not (res.body.header and res.body.header.revision) then
        return nil, "etcd response missing header.revision"
    end
    return res
end


function _M.set(key, value)
    return write("set", key, value)
end


function _M.delete(key)
    return write("delete", key)
end


function _M.set_and_get(key, value)
    local put = assert(_M.set(key, value))
    local got = assert(core_etcd.get(key))
    assert(got.body.node and got.body.node.modifiedIndex == tonumber(put.body.header.revision))
    return got
end


return _M
