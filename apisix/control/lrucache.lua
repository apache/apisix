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

local stats = require("apisix.core.lrucache_stats")
local response = require("apisix.core.response")
local date_utc = os.date
local format = string.format
local ngx = ngx
local require = require
local render
local page = [[
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>LRU cache statistics – Apache APISIX</title>
<style>
* {box-sizing:border-box}
body {margin:0;background:#f4f6f7;color:#1f2e37;font:1rem/1.45 system-ui,sans-serif;
      font-variant-numeric:tabular-nums}
header {background:#1e2d35;color:white;padding:1rem 5%;font-weight:700}
code {font:0.9em ui-monospace,monospace;color:#48636d}
header code {border-left:1px solid #788890;margin-left:1rem;padding-left:1rem;color:#c7d8df}
main {width:90%;max-width:76rem;margin:3rem auto}
section {display:flex;align-items:center;justify-content:space-between;gap:1rem;flex-wrap:wrap}
h1 {font-size:clamp(1.8rem,4vw,2.6rem);letter-spacing:-.045em;margin:0}
p {margin:.25rem 0;color:#48616c}
.missing {margin-top:1rem;padding:.75rem 1rem;border-left:3px solid #48636d;background:white}
aside,.process {border:1px solid #c7d6dc;border-radius:.6rem;background:white;padding:.8rem 1.2rem}
.process {margin-top:1rem;padding:0;overflow:hidden}
summary {cursor:pointer;padding:1rem 1.4rem;font-weight:650;color:#213b45}
summary:focus-visible {outline:2px solid #246780;outline-offset:-3px}
.process[open] > summary {background:#edf4f4}
summary code {margin-left:.6rem}
.row,dl {display:grid;grid-template-columns:1.5fr repeat(3,1fr);gap:.8rem;overflow-wrap:anywhere}
.row {grid-template-columns:1.5fr repeat(3,1fr) auto;align-items:center;
      border-top:1px solid #dbe4e8}
.row::-webkit-details-marker {display:none}
.row:hover,details[open] > .row {background:#f6fafa}
small,dt {display:block;color:#49636e;font-size:.86rem;font-weight:400}
.row > span:first-child {font-family:ui-monospace,monospace}
.row small {font-family:system-ui,sans-serif}
.row b {font-size:.88rem;color:#296270}
.hide,details[open] > .row .show {display:none}
details[open] > .row .hide {display:inline}
article {border-top:1px solid #dbe4e8;padding:0 1.4rem 1rem}
h2 {font-size:1rem;margin:1rem 0 .6rem}
dl,dd {margin:0}
dd {font-weight:650}
@media(max-width:760px) {
  .row,dl {grid-template-columns:1fr 1fr}
  .row > span:first-child {grid-column:1/-1}
  header code {display:block;margin:0;border:0;padding:0}
  main {margin:1rem auto}
}
</style>
<header>Apache APISIX <code>Control API /v1/lrucache</code></header>
<main>
<section>
<div>
<p><strong>Data-plane diagnostics</strong></p>
<h1>LRU cache statistics</h1>
<p>Read-only counters for the current data-plane instance.</p>
</div>
{% if enabled then %}
<aside><strong>Process snapshots · {{#processes}} of {{#processes + #missing}}</strong>
<p>Reporting window · Last 60 seconds or since cache creation</p></aside>
{% end %}
</section>
{% if not enabled then %}
<p>Statistics are disabled. Configure the lrucache-stats shared dictionary to enable them.</p>
{% else %}
{% if #missing > 0 then %}
<p class="missing"><strong>Snapshot unavailable</strong> ·
{% for i, slot in ipairs(missing) do %}{% if i > 1 then %}, {% end %}{{label(slot)}}{% end %}
<br>These processes have not reported yet or their snapshots have expired.</p>
{% end %}
{% for index, proc in ipairs(processes) do %}
<details class="process"{% if index == 1 then %} open{% end %}>
<summary>{{label(proc)}} <code>PID {{proc.pid}}</code>
<small>Sampled {{date(proc.sampled_at)}} UTC · {{#proc.caches}} caches</small></summary>
{% for _, c in ipairs(proc.caches) do %}
<details>
<summary class="row">
<span><small>Cache name</small>{{c.name}} <code>#{{c.id}}</code></span>
<span><small>Entries</small>{{c.occupied}}</span>
<span><small>Capacity (slots)</small>{{c.capacity}}</span>
<span><small>Hit rate</small>{{rate(c)}}</span>
<b><span class="show">Show details ▾</span><span class="hide">Hide details ▴</span></b>
</summary>
<article>
<h2>Configuration and lookups</h2>
<dl>
<div><dt>TTL</dt><dd>{{c.ttl}} s</dd></div>
<div><dt>Hits</dt><dd>{{c.hits}}</dd></div>
<div><dt>Misses</dt><dd>{{c.misses}}</dd></div>
<div><dt>Live evictions</dt><dd>{{c.capacity_evictions}}</dd></div>
</dl>
<h2>Actual loads by cause</h2>
<dl>
<div><dt>Missing key</dt><dd>{{c.loads_missing}}</dd></div>
<div><dt>TTL expiry</dt><dd>{{c.loads_expired}}</dd></div>
<div><dt>Version change</dt><dd>{{c.loads_version}}</dd></div>
<div><dt>Total loads</dt><dd>{{c.loads_missing + c.loads_expired + c.loads_version}}</dd></div>
</dl>
<p>{{date(c.window_start)}} → {{date(proc.sampled_at)}} UTC</p>
</article>
</details>
{% end %}
</details>
{% end %}
{% end %}
</main>
</html>
]]


local function date(timestamp)
    return date_utc("!%Y-%m-%d %H:%M:%S", timestamp)
end


local function label(proc)
    if proc.worker_id then
        return format("Worker %02d", proc.worker_id + 1)
    end
    return "Privileged agent"
end


local function rate(cache)
    local total = cache.hits + cache.misses
    if total == 0 then
        return "No requests"
    end
    return format("%.1f%%", 100 * cache.hits / total)
end


return function()
    local data = stats.read()
    local accept = ngx.var.http_accept
    if accept and accept:find("text/html", 1, true) then
        render = render or require("resty.template").compile(page)
        data.date = date
        data.label = label
        data.rate = rate
        response.set_header("Content-Type", "text/html")
        return 200, render(data)
    end
    return 200, data
end
