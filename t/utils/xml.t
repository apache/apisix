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
use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
log_level("info");

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!defined $block->request) {
        $block->set_value("request", "GET /t");
    }
});

run_tests;

__DATA__

=== TEST 1: parse documents into the same table as xml2lua
--- config
    location /t {
        content_by_lua_block {
            local core = require("apisix.core")
            local xml = require("apisix.utils.xml")
            local xml2lua = require("xml2lua")
            local tree = require("xmlhandler.tree")

            local docs = {
                [[<a>1</a>]],
                [[<a> x &lt; y &#65;&#x42; </a>]],
                [[<a><b>1</b><b>2</b><c/></a>]],
                "<?xml version=\"1.0\"?>\n<a x=\"1\" y:z = 'q &gt; r'>t</a>\n",
                "<a><!-- c > d --><![CDATA[ x < y ]]><?pi v='1'?></a>",
                [[<!DOCTYPE a SYSTEM "a.dtd"><a>1</a>]],
                [[<!DOCTYPE a SYSTEM "a[1].dtd"><a>1</a>]],
                [[<!DOCTYPE a SYSTEM "a>b.dtd"><a>1</a>]],
                [[<!DOCTYPE a SYSTEM 'a[1].dtd' [ <!ELEMENT a ANY> ]><a>1</a>]],
                "<!DOCTYPE a [ <!ELEMENT a ANY> ]>\n<a>1</a>",
                "<!DOCTYPE a [ <!-- don't --> ]><a>1</a>",
                [[<!DOCTYPE a SYSTEM "a.dtd" [ <!ENTITY b "[ ]>"> ]><a>1</a>]],
                [[<a _="1"/>]],
                [[<a _="1" b="2">3</a>]],
                [[<a><b>1</b></a><a><b>2</b></a><c/>]],
                "<s:a\n k=\"v\" ><s:b k='1' /></s:a >",
            }
            for _, doc in ipairs(docs) do
                local handler = tree:new()
                xml2lua.parser(handler):parse(doc)
                assert(core.table.deep_eq(xml.parse(doc), handler.root), doc)
            end
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 2: malformed documents are rejected
--- config
    location /t {
        content_by_lua_block {
            local xml = require("apisix.utils.xml")
            for _, doc in ipairs({
                "text", "<a", "<a>", "<a></b>", "</a>", "<a><!-- x </a>",
                "<a><![CDATA[ x </a>", "<a/><?xml version=\"1.0\"?>", "<!DOCTYPE a [ <a/>",
                "<!DOCTYPE a \"><a/>", "<a>1</a x=\"1\">",
            }) do
                local ok, err = pcall(xml.parse, doc)
                assert(not ok, doc)
                ngx.print(err)
            end
        }
    }
--- response_body
Error Parsing XML [char=1]
Error Parsing XML [char=1]
Incomplete XML Document [char=4]
Unbalanced Tag (/b) [char=4]
Unbalanced Tag (/a) [char=1]
Error Parsing XML [char=4]
Error Parsing XML [char=4]
XMLDecl not at start of document [char=5]
Error Parsing XML [char=1]
Error Parsing XML [char=1]
End Tag Attributes Invalid (/a) [char=4]



=== TEST 3: parse time grows linearly with the document
--- config
    location /t {
        content_by_lua_block {
            local xml = require("apisix.utils.xml")
            local rep = string.rep
            local size = 512 * 1024
            local name = rep("a", size)
            local docs = {
                "<" .. name .. ">x</" .. name .. ">",
                "<a " .. name .. rep(" ", size) .. "></a>",
                "<a " .. rep("=", size) .. "></a>",
                "<a>x" .. rep(" ", size) .. "y</a>",
                "<a>" .. rep(" ", size) .. "</a>",
                "<a>" .. rep("<![CDATA[", size / 8) .. "></a>",
                "<!DOCTYPE" .. rep(" ", size) .. "><a>1</a>",
                rep("<!DOCTYPE[", size / 8) .. ">",
                "<!DOCTYPE a [" .. rep("[", size) .. rep("]", size) .. "><a>1</a>",
                "<!DOCTYPE a [" .. rep("<!---->", size / 8) .. "]><a>1</a>",
                rep("<a/>", size / 4),
                "<!DOCTYPE" .. rep("\"", size + 1) .. "><a>1</a>",
                "<a x=?\"" .. rep(">", size),
            }

            local start = os.clock()
            for _, doc in ipairs(docs) do
                pcall(xml.parse, doc)
            end
            local elapsed = os.clock() - start
            assert(elapsed < 2, "took " .. elapsed .. "s")
            ngx.say("passed")
        }
    }
--- response_body
passed



=== TEST 4: a DOCTYPE ends behind its internal subset
--- config
    location /t {
        content_by_lua_block {
            local xml = require("apisix.utils.xml")
            for _, subset in ipairs({
                [[<!ENTITY b "]>">]], "<!-- ]> ' -->", "<?b ]> ' ?>",
            }) do
                local doc = "<!DOCTYPE a [ " .. subset .. "]><a>1</a>"
                assert(xml.parse(doc).a == "1", doc)
            end
            ngx.say("passed")
        }
    }
--- response_body
passed
