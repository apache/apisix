use t::APISIX 'no_plan';

repeat_each(1);
no_long_string();
no_root_location();
no_shuffle();

add_block_preprocessor(sub {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    if (!$block->no_error_log) {
        $block->set_value("no_error_log", "[error]");
    }
});

run_tests();

__DATA__

=== TEST: 1: empty paginated list with valid page_size returns 200 and []
--- request
GET /apisix/admin/consumers?page=1&page_size=10
--- more_headers
X-API-KEY: edd1c9f034335f136f87ad84b625c8f1
--- response_body
{"total":0,"list":[]}

=== TEST: 2: empty paginated list with invalid page_size returns 400
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t("/apisix/admin/consumers?page=1&page_size=2",
                ngx.HTTP_GET,
                nil,
                nil
            )
            ngx.status = code
            ngx.say(body)
        }
    }
--- error_code: 400

=== TEST: 3: missing seg_id with pagination query returns 404
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t("/apisix/admin/consumers/nao-existe?page=1&page_size=10",
                ngx.HTTP_GET,
                nil,
                nil
            )
            ngx.status = code
            ngx.say(body)
        }
    }
--- error_code: 404

=== TEST: 4: missing seg_sub_path with pagination query returns 404
--- config
    location /t {
        content_by_lua_block {
            local t = require("lib.test_admin").test
            local code, body = t("/apisix/admin/consumers/joao/credentials?page=1&page_size=10",
                ngx.HTTP_GET,
                nil,
                nil
            )
            ngx.status = code
            ngx.say(body)
        }
    }
--- error_code: 404
