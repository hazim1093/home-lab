# Hallon - Raspberry Pi Zigbee2MQTT

Zigbee2MQTT (Docker, ConBee) on a Pi 3B+ -> MQTT (`mqtt.lab`) -> Home Assistant (k3s). UI: `http://<pi-ip>:8080`.

## Deploy

GitOps: the Pi runs `ansible-pull` every 5 min (`hallon-pull.timer`) against this public repo and applies
`ansible/playbook.yml` to itself. Push to `main` and wait; no credentials on the Pi. Hand edits on the Pi are reverted.

**One-time setup** (new Pi):

1. `ansible-playbook -i ansible/inventory.yml ansible/bootstrap.yml` - installs tooling, creates the Pi's age key
   (`/etc/hallon/age.key`, stays on the Pi) and the timer, prints the Pi's age public key.
2. Add that public key to the hallon rule in `/.sops.yaml`, then `sops updatekeys ansible/secrets.sops.yml`.
3. Commit and push.

The Z2M network key is `ansible/secrets.sops.yml` (SOPS, edit with `sops`). Never change it: it orphans every paired device.

## Key Info

- **MQTT Broker**: `mqtt.lab` (192.168.0.202, runs in k3s)
- **Radios**: ConBee (`zigbee_device`) and the Thread dongle (`thread_device`) are `/dev/serial/by-id/...` paths in `ansible/secrets.sops.yml`, so they can't swap places when `/dev/ttyACM*` renumbers
- **Z2M version**: `zigbee2mqtt_version` in `ansible/group_vars/raspberry_pi.yml` (files live in `/opt/zigbee2mqtt`)

## Thread + Matter

Two more services in the same compose project, both on the host network:

| Service | Ports | Notes |
|---|---|---|
| `otbr` (OpenThread Border Router) | REST `:8081`, web UI `:8082` | REST is firewalled to `k3s_node_ip` (`hallon-firewall.service`); the UI is open on the LAN |
| `matter-server` | `:5580` (WebSocket `/ws` and web UI) | Open on the LAN, no auth: the UI shares the port with the WebSocket HA uses |

`/opt/zigbee2mqtt/otbr` holds the Thread dataset and `/opt/zigbee2mqtt/matter` the Matter fabric credentials. Both are generated at runtime and not backed up yet. A swapped dongle or rebuilt Pi means re-pairing.

Home Assistant is set up by hand in its UI, nothing in git: add the *OpenThread Border Router* integration at `http://<pi-ip>:8081` and the *Matter* integration at `ws://<pi-ip>:5580/ws`.

## Metrics

Two containers worth of data for Grafana, all pulled by the cluster - nothing is pushed from the Pi:

- `node-exporter` exposes host CPU, load, RAM, disk/network and thermals on `:9100` (host network).
- `docker-containers.timer` runs every minute and writes container state - `docker_container_restarts_total`,
  `_start_time_seconds`, `_running`, `_oom_killed` - into node_exporter's textfile collector. Docker's
  restart count only exists in the daemon API, so it is read there (no exporter exposes it).

The k3s Grafana Alloy scrapes the Pi (address in `ansible/inventory.yml`) on `:9100` as job `pi-node-exporter`, instance `hallon`, and remote-writes
to the same Grafana Cloud stack as the cluster. Labels stay minimal (no namespace/pod), so the Pi is never read
as a Kubernetes node.

```bash
curl -s localhost:9100/metrics | grep -E 'node_cpu_seconds_total|docker_container_'
systemctl list-timers docker-containers.timer   # last/next collection
cat /var/lib/node_exporter/textfile_collector/docker_containers.prom
```

## Common Commands

```bash
# Run the pull now / last run
sudo systemctl start hallon-pull.service
journalctl -u hallon-pull.service -n 50

# Logs
docker logs -f zigbee2mqtt

# Update: bump zigbee2mqtt_version in group_vars/raspberry_pi.yml and push

# Test MQTT
mosquitto_sub -h mqtt.lab -t 'zigbee2mqtt/#' -v

# Check ConBee
ls -l /dev/ttyACM*
```
