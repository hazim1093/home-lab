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
- **ConBee Device**: `/dev/ttyACM0`
- **Z2M version**: `zigbee2mqtt_version` in `ansible/group_vars/raspberry_pi.yml` (files live in `/opt/zigbee2mqtt`)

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
