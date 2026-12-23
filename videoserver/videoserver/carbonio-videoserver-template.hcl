# SPDX-FileCopyrightText: 2026 Zextras <https://www.zextras.com>
#
# SPDX-License-Identifier: AGPL-3.0-only

# Generated from the packaged template by carbonio-videoserver setup and, in the sidecar image,
# at container start: local edits to this file are overwritten.
# To change the values, set them in /etc/zextras/service-discover/carbonio-videoserver.env
# (KEY=value lines; in the sidecar image, container environment variables).
# Invalid values fall back to the defaults printed at the end of carbonio-videoserver setup.

{{ $duration := "^([0-9]+(ns|us|ms|s|m|h))+$" -}}
{{ $check_timeout := "1s" }}{{ if env "CHECK_TIMEOUT" | regexMatch $duration }}{{ $check_timeout = env "CHECK_TIMEOUT" }}{{ end -}}
{{ $check_interval := "5s" }}{{ if env "CHECK_INTERVAL" | regexMatch $duration }}{{ $check_interval = env "CHECK_INTERVAL" }}{{ end -}}
services {
  check {
    tcp      = "127.0.0.1:8088"
    timeout  = "{{ $check_timeout }}"
    interval = "{{ $check_interval }}"
  }

  meta = {
    prom_port = "21515"
  }
  tags = [
    "prometheus-exporter"
  ]

  connect {
    sidecar_service {
      proxy {
        local_service_address = "127.0.0.1"
        expose {
          paths = [
            {
              path            = "/internal/metrics",
              local_path_port = 7088
              listener_port   = 21515
            }
          ]
        }
        upstreams             = [
          {
            destination_name   = "carbonio-message-broker"
            local_bind_address = "127.0.0.1"
            local_bind_port    = 20001
          }
        ]
      }
    }
  }

  name = "carbonio-videoserver"
  port = 8088
}
