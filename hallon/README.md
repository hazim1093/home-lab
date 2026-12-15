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

## Thread / Matter

`otbr` (OpenThread Border Router) + `matter-server` run next to Z2M, host-networked. Radio: nRF52840 dongle
flashed with the OpenThread **RCP** firmware (one-time, from the laptop; see Nordic's `ot-rcp` / `nrf-connect` sample).

1. Plug the dongle in, find its stable path: `ls -l /dev/serial/by-id/` and set `thread_device` in `group_vars/raspberry_pi.yml`.
2. In Home Assistant: add **OpenThread Border Router** (`http://<pi-ip>:8081`) and **Matter** (`ws://<pi-ip>:5580/ws`).
3. Commission devices with the HA companion app. Thread dataset/state persist in `/opt/zigbee2mqtt/{otbr,matter}`.

## Key Info

- **MQTT Broker**: `mqtt.lab` (192.168.0.202, runs in k3s)
- **ConBee Device**: `/dev/ttyACM0`
- **Z2M version**: `zigbee2mqtt_version` in `ansible/group_vars/raspberry_pi.yml` (files live in `/opt/zigbee2mqtt`)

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
