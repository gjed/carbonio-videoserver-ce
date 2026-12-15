# Carbonio Video Server CE

[![Contributors][contributors-badge]][contributors]
[![Activity][activity-badge]][activity]
[![License][license-badge]](COPYING)
[![Project][project-badge]][project]

Carries the audio and video of Carbonio meetings. Community edition.

- Installation: [Carbonio CE guide](https://docs.zextras.com/carbonio-ce/html/install/toc.html)

> Proof of concept: this branch ships [LiveKit](https://github.com/livekit/livekit) server 1.14.0 instead of Janus.
> It is not a release.

## Configuration

The package installs LiveKit as `carbonio-videoserver.service`, running as user `videoserver`. Two files configure it:

- `/etc/carbonio/videoserver/livekit.env`: the node IP (`NODE_IP`), the only setting that depends on the host. The
  setup creates it and never changes it afterwards; the package never touches it.
- `/etc/carbonio/videoserver/livekit.yaml`: everything else. Neither the setup nor the package scripts modify it, so
  an upgrade replaces it silently unless you edited it.

### What the setup does

`pending-setups` runs `carbonio-videoserver setup` (pending setup 621), which:

- registers the `carbonio-videoserver` service in Carbonio Mesh and allows `carbonio-ws-collaboration` and
  `carbonio-proxy` to reach it; its sidecar opens `127.0.0.1:20001` towards `carbonio-ws-collaboration`, where
  LiveKit posts its webhooks (`webhook.urls` in `livekit.yaml`). Until the setup has run after an upgrade from a build
  without webhooks, LiveKit starts as usual and its webhooks fail;
- creates the LiveKit API key pair once for the whole cluster, in Consul under `carbonio-videoserver/livekit/`, and
  writes it to `/etc/carbonio/videoserver/livekit-keys.yaml` (owner `root:videoserver`, mode `0640`). LiveKit signs its
  webhooks with that key: the service reads its name from the file at every start;
- creates `livekit.env` when it does not exist, with `NODE_IP` set to the first of: a `node_ip` still in
  `livekit.yaml`, the `nat_1_1_mapping` of a previous Janus configuration in `/etc/janus/janus.jcfg`, the public IPv4
  address returned by `ifconfig.me`, the first local address of the host. An existing `livekit.env` is never changed;
- restarts `carbonio-videoserver-sidecar.service` and `carbonio-videoserver.service`.

### Check the node IP after the installation

`NODE_IP` is the address the clients send audio and video to, like `nat_1_1_mapping` for Janus. Check it:

```bash
cat /etc/carbonio/videoserver/livekit.env
```

Edit it by hand when the detected value is wrong:

- **Different IPs for outgoing and incoming traffic**: `ifconfig.me` returns the outgoing address; set the public
  address the clients reach.
- **Video server not exposed to the Internet (LAN-only deployments)**: set the private IP of the host.
- **Users joining from different networks**: set a public address reachable from both the internal and the external
  networks, and allow it in the firewall and NAT rules of both.

```bash
NODE_IP=203.0.113.102
```

After every change to `livekit.env` or `livekit.yaml`, restart the video server:

```bash
systemctl restart carbonio-videoserver.service
```

A restart disconnects every participant of the meetings running on this node. The service does not start without
`livekit.env`: run the setup again to recreate it. A `node_ip` in the `rtc` section of `livekit.yaml` takes precedence
over `livekit.env`; leave it out.

Upgrading from an earlier proof-of-concept build, whose setup wrote `rtc.node_ip` into `livekit.yaml`: the package moves
that value to `livekit.env` and restores the packaged `livekit.yaml` without a prompt. If you had also changed other
settings in `livekit.yaml`, dpkg handles it as an edited configuration file as usual, and the setup reports when a
`node_ip` is still there.

### Ports

| Port        | Protocol | Open to                                  | Purpose                                          |
|-------------|----------|------------------------------------------|--------------------------------------------------|
| 20000-40000 | UDP      | clients (Internet), TURN server          | audio and video, same rule as Janus              |
| 7880        | TCP      | nobody: listens on `127.0.0.1` only      | API and signalling, reached through the Mesh     |
| 20001       | TCP      | nobody: the sidecar, on `127.0.0.1` only | webhooks to `carbonio-ws-collaboration`          |

Browsers reach the signalling through the Carbonio proxy on 443/TCP (WebSocket), under `/services/videoserver/`.
There is no ICE/TCP port, no embedded TURN server and no Prometheus listener; clients behind a firewall that blocks
UDP need the Carbonio TURN server.

### Other settings

- LiveKit stops on any key it does not know. If you edited `livekit.yaml` and an upgrade ships a new one, merge your
  changes into it (dpkg keeps the packaged file as `livekit.yaml.dpkg-dist` if you keep yours).
- Do not change `port`, `bind_addresses`, `key_file` or `webhook.urls`: the Mesh sidecar, its health check and the
  setup rely on them. Carbonio WSC learns who is connected from the webhooks, and it accepts only those signed with
  the cluster key pair.
- Keep `token_revocation.enabled: true`: Carbonio relies on it to remove a participant from a meeting.
- `audio` decides who is shown as talking: a level louder than -65 dBov during at least 25% (40 ms) of a 160 ms
  window, close to the Janus audio bridge of Carbonio (mean of 10 packets above -65 dBov). Lower `active_level` or
  raise `min_percentile` to ignore background noise. Never set `update_interval` to 0: LiveKit then stops detecting
  speakers and spins a CPU core for every room.
- Clients receive no STUN or TURN server unless you set `rtc.stun_servers` or `rtc.turn_servers`. Upstream LiveKit
  hands out public Google and Twilio STUN servers in that case; this package removes that fallback
  (`livekit-no-default-stun-servers.patch`), so browsers never contact a third-party STUN server, as with Janus.
- Health: `curl http://127.0.0.1:7880/` answers `OK`. Logs: `journalctl -u carbonio-videoserver.service`.
- `/usr/lib/sysctl.d/60-carbonio-videoserver.conf` raises the UDP buffer limits.

[contributors-badge]: https://img.shields.io/github/contributors/zextras/carbonio-videoserver-ce "Contributors"
[contributors]: https://github.com/zextras/carbonio-videoserver-ce/graphs/contributors "Contributors"
[activity-badge]: https://img.shields.io/github/commit-activity/m/zextras/carbonio-videoserver-ce "Activity"
[activity]: https://github.com/zextras/carbonio-videoserver-ce/pulse "Activity"
[license-badge]: https://img.shields.io/badge/license-AGPL--3.0--only-blue "License"
[project-badge]: https://img.shields.io/badge/project-carbonio-informational "Project Carbonio"
[project]: https://www.zextras.com/carbonio/ "Project Carbonio"
