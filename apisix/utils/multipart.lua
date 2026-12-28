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
local multipart    = require("multipart")
local str_find     = string.find
local str_gmatch   = string.gmatch
local str_lower    = string.lower
local str_sub      = string.sub

-- the multipart module trims a part name with a backtracking pattern, so keep
-- long runs of spaces away from it
local SPACE_RUN = ("%s"):rep(64)

local _M = {}


local function is_padded_name(line)
    for param in str_gmatch(line, "[^;]+") do
        if str_find(param, "^%s*[Nn][Aa][Mm][Ee]=") and str_find(param, SPACE_RUN) then
            return true
        end
    end
    return false
end


-- Reads the same lines as headers as the multipart module does: the headers of
-- a part end at "\r\n\r\n" or at the first line that is not a header.
local function has_padded_part_name(body, boundary)
    local in_headers = true
    for line, line_end in str_gmatch(body, "([^\r\n]+)()") do
        if str_sub(line, 1, 2) == "--" and str_sub(line, 3, #boundary + 2) == boundary then
            in_headers = true
        elseif in_headers then
            local is_header = str_find(line, "%S:%s*%S")
            if str_lower(str_sub(line, 1, 19)) == "content-disposition" then
                if is_padded_name(line) then
                    return true
                end
                is_header = true
            end
            in_headers = is_header and str_sub(body, line_end, line_end + 3) ~= "\r\n\r\n"
        end
    end
    return false
end


-- Parse a multipart/form-data body with the multipart module.
-- Returns nil and an error when a part name is padded with spaces.
function _M.parse(body, content_type)
    if body then
        -- without a boundary every line starting with "--" counts as one
        local boundary = multipart("", content_type)._boundary or ""
        if has_padded_part_name(body, boundary) then
            return nil, "invalid Content-Disposition header"
        end
    end
    return multipart(body, content_type)
end


return _M
