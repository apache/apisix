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
local pcall   = pcall
local profile = require("apisix.core.profile")
local lfs = require("lfs")

local _M = {}
local max_doc_size = 512 * 1024
local aliases = {
    ["serverless-pre-function"] = "serverless",
    ["serverless-post-function"] = "serverless",
}


local function read_doc(slug, lang)
    local path = profile.apisix_home .. "/docs/" .. lang .. "/latest/plugins/" .. slug .. ".md"
    if lfs.symlinkattributes(path, "mode") ~= "file" then
        return nil
    end
    local file, err = io.open(path, "rb")
    if not file then
        return nil, err
    end
    local content, read_err = file:read(max_doc_size + 1)
    file:close()
    if read_err or (content and #content > max_doc_size) then
        return nil, "failed to read plugin documentation"
    end
    return content
end


function _M:get(name, _, sub_path, args)
    if not name or #name > 64 or not name:match("^[a-zA-Z0-9][a-zA-Z0-9_-]*$")
       or (sub_path and sub_path ~= "")
    then
        return 400, {error_msg = "invalid plugin identifier"}
    end
    local lang = args and args.lang or "en"
    if lang ~= "en" and lang ~= "zh" then
        return 400, {error_msg = "unsupported plugin documentation language"}
    end
    local slug = aliases[name] or name
    local content, err = read_doc(slug, lang)
    if not content and not err then
        lang = lang == "zh" and "en" or "zh"
        content, err = read_doc(slug, lang)
    end
    if err then
        return 500, {error_msg = "failed to read plugin documentation"}
    end
    if not content then
        return 404, {error_msg = "plugin documentation not found"}
    end
    return 200, {slug = slug, lang = lang, content = content}
end


return _M
