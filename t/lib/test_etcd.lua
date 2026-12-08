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
local fetch_local_conf = require("apisix.core.config_local").local_conf
local v3_adapter       = require("apisix.admin.v3_adapter")
local etcd             = require("resty.etcd")
local clone_tab        = require("table.clone")
local tonumber         = tonumber


local _M = {}


local function new_raw_cli()
    local local_conf, err = fetch_local_conf()
    if not local_conf then
        return nil, nil, err
    end

    local etcd_conf = clone_tab(local_conf.etcd)
    local prefix = etcd_conf.prefix
    etcd_conf.http_host = etcd_conf.host
    etcd_conf.host = nil
    etcd_conf.prefix = nil
    etcd_conf.protocol = "v3"
    etcd_conf.api_prefix = "/v3"

    if local_conf.apisix.ssl and local_conf.apisix.ssl.ssl_trusted_certificate then
        etcd_conf.trusted_ca = local_conf.apisix.ssl.ssl_trusted_certificate
    end

    etcd_conf.ssl_verify = true
    if etcd_conf.tls then
        if etcd_conf.tls.verify == false then
            etcd_conf.ssl_verify = false
        end

        if etcd_conf.tls.cert then
            etcd_conf.ssl_cert_path = etcd_conf.tls.cert
            etcd_conf.ssl_key_path = etcd_conf.tls.key
        end

        if etcd_conf.tls.sni then
            etcd_conf.sni = etcd_conf.tls.sni
        end
    end

    local cli, cli_err = etcd.new(etcd_conf)
    if not cli then
        return nil, nil, cli_err
    end

    return cli, prefix
end
_M.new = new_raw_cli


function _M.set(key, value, ttl)
    local etcd_cli, prefix, err = new_raw_cli()
    if not etcd_cli then
        return nil, err
    end

    local res
    if ttl then
        local data, grant_err = etcd_cli:grant(tonumber(ttl))
        if not data then
            return nil, grant_err
        end

        res, err = etcd_cli:set(prefix .. key, value, {prev_kv = true, lease = data.body.ID})
        if not res then
            return nil, err
        end

        res.body.lease_id = data.body.ID
    else
        res, err = etcd_cli:set(prefix .. key, value, {prev_kv = true})
    end
    if not res then
        return nil, err
    end

    if etcd_cli.close then
        etcd_cli:close()
    end

    if res.body.error then
        return nil, res.body.error
    end

    if res.body.header and res.body.header.revision then
        res.headers["X-Etcd-Index"] = res.body.header.revision
    end

    v3_adapter.to_v3(res.body, "set")
    res.body.node = {
        key = prefix .. key,
        value = value,
    }
    res.status = 201
    if res.body.prev_kv then
        res.status = 200
        res.body.prev_kv = nil
    end

    return res, nil
end


function _M.delete(key)
    local etcd_cli, prefix, err = new_raw_cli()
    if not etcd_cli then
        return nil, err
    end

    local res, err = etcd_cli:delete(prefix .. key)
    if not res then
        return nil, err
    end

    if etcd_cli.close then
        etcd_cli:close()
    end

    if res.body.header and res.body.header.revision then
        res.body.kvs = nil
        res.body.message = "Key not found"
        res.reason = "Not found"
        res.status = 404
        return res, nil
    end

    v3_adapter.to_v3(res.body, "delete")
    res.body.node = {}
    res.body.key = prefix .. key

    return res, nil
end


return _M
