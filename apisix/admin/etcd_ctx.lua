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
-- Transfer the private operations while the nginx master loads APISIX.
-- A worker loading this module again cannot acquire either operation.
local ngx_get_phase = ngx.get_phase
local error = error
local tostring = tostring
local request_writer, plugin_list_writer
local access = {}


function access.install(new_admin_writer, write_plugin_list)
    if ngx_get_phase and ngx_get_phase() == "init" then
        request_writer = new_admin_writer
        plugin_list_writer = write_plugin_list
    end
end


function access.take()
    if ngx_get_phase and ngx_get_phase() == "init" then
        local new_admin_writer, write_plugin_list = request_writer, plugin_list_writer
        request_writer, plugin_list_writer = nil, nil
        return new_admin_writer, write_plugin_list
    end
end


return setmetatable({}, {
    __metatable = false,
    __index = access,
    __newindex = function(_, name)
        error("cannot modify protected etcd_ctx field: " .. tostring(name), 2)
    end,
})
