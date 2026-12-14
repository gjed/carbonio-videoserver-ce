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
    http     = "http://127.0.0.1:7880/"
    method   = "GET"
    timeout  = "{{ $check_timeout }}"
    interval = "{{ $check_interval }}"
  }

  connect {
    sidecar_service {
      proxy {
        local_service_address = "127.0.0.1"
        upstreams = [
          # livekit.yaml posts the LiveKit webhooks to this address
          {
            destination_name   = "carbonio-ws-collaboration"
            local_bind_address = "127.0.0.1"
            local_bind_port    = 20001
          }
        ]
      }
    }
  }

  name = "carbonio-videoserver"
  port = 7880
}
