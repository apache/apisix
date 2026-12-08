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

# The defaults shared by the test files of the business TLS session tickets.
package t::lib::SslSessionTicket;

use strict;
use warnings;

# The same node id in every test, as a restarted node keeps it: the policy
# registered by the previous test is then replaced, not left in conflict.
my $node_yaml = <<_EOC_;
apisix:
  id: ssl-session-ticket-test
  node_listen: 1984
  proxy_mode: http&stream
  stream_proxy:
    tcp:
      - 9100
  enable_resolv_search_opt: false
deployment:
  role: traditional
  role_traditional:
    config_provider: etcd
  admin:
    admin_key: null
_EOC_


# `--- control_plane: true` runs the node as a control_plane, the only role
# that executes the local policy
sub node_yaml_config {
    my ($block) = @_;

    if (!defined $block->yaml_config) {
        my $yaml = $node_yaml;
        if ($block->control_plane) {
            $yaml =~ s/role: traditional\n  role_traditional:/role: control_plane\n  role_control_plane:/;
        }
        $block->set_value("yaml_config", $yaml);
    }
}


sub block_defaults {
    my ($block) = @_;

    # the keys are only stored with data encryption on and a private keyring
    my $yaml = $block->yaml_config;
    my $extra = $block->extra_yaml_config // "";
    if (defined $yaml && $yaml !~ /data_encryption/ && $extra !~ /data_encryption/) {
        $yaml =~ s/^apisix:\n/apisix:\n  data_encryption:\n    enable_encrypt_fields: true\n    keyring:\n      - kL6oUAWX1wOJ4QTKiSaEkoHnCs7gb3xR\n/m;
        $block->set_value("yaml_config", $yaml);
    }

    # The node id is the same in every test: when two tests start within the
    # same second, server-info finds its own unchanged record in etcd and has
    # no lease to keep alive. Not related to the session tickets.
    if (!defined $block->error_log && !defined $block->no_error_log
        && !defined $block->grep_error_log && !defined $block->ignore_error_log)
    {
        $block->set_value("no_error_log",
                          [qr/\[error\](?!.*failed to get lease_id from shdict)/]);
    }
}


# The business HTTPS (port 1994) and Stream TLS (port 2005) listeners, as
# apisix/cli/ngx_tpl.lua renders them, that tell what the connection has.
sub listener_block {
    my ($block) = @_;

    if (!$block->request) {
        $block->set_value("request", "GET /t");
    }

    if (!defined $block->yaml_config) {
        $block->set_value("yaml_config", $node_yaml . <<_EOC_);
plugin_attr:
  ssl-session-ticket:
    enabled: true
    key_source: external
_EOC_
    }

    my $config = $block->config // "";
    $block->set_value("config", $config . <<_EOC_);
    location = /reused {
        content_by_lua_block {
            require("lib.ssl_session_ticket").respond()
        }
    }
_EOC_

    if (!defined $block->stream_server_config) {
        $block->set_value("stream_server_config", <<_EOC_);
    listen 2005 ssl;
    ssl_certificate             cert/apisix.crt;
    ssl_certificate_key         cert/apisix.key;
    ssl_session_tickets off;
    apisix_ssl_session_ticket_takeover on;

    ssl_client_hello_by_lua_block {
        apisix.ssl_client_hello_phase()
    }

    ssl_certificate_by_lua_block {
        apisix.ssl_phase()
    }

    content_by_lua_block {
        local sock = ngx.req.socket()
        sock:receive()
        require("lib.ssl_session_ticket").respond()
    }
_EOC_
    }
    $block->set_value("stream_conf_enable", 1);

    block_defaults($block);
}

1;
