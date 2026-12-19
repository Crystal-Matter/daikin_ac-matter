# Daikin AC Matter

Bridge Daikin air conditioners to a Matter controller. The bridge exposes each unit as a Thermostat with Fan Control: power, mode (auto, cool, heat, dry and fan), set point, room temperature, fan speed and louvre swing. It polls each unit every 30 seconds and reports unreachable units independently. [Daikin AC](https://github.com/stakach/daikin_ac) · [Crystal Matter](https://github.com/Crystal-Matter/matter)

Supports units with a BRP069 series Wi-Fi adapter (plain HTTP) and the newer BRP072C series (HTTPS, using the 13 digit key printed on the adapter). Older HTTPS adapter firmware that lacks secure TLS renegotiation, such as 1_16_0, is supported too.

## Configuration

1. Connect each unit to your Wi-Fi with the Daikin app and give it a fixed IP address on your router.
2. For BRP072C adapters, note the 13 digit `KEY` printed on the adapter sticker.
3. Copy `config.example.yaml` to `config.yaml` and fill in each unit.

```yaml
air_conditioner:
  - host: "192.0.2.20"
    key: "0123456789012"
    name: "Living Room AC"
  - host: "192.0.2.21"
    name: "Bedroom AC"
    swing: vertical
```

| Field | Default | Purpose |
| --- | --- | --- |
| `host` | Required | LAN IP address or host name of the adapter |
| `key` | None | 13 digit key printed on BRP072C adapters. Selects HTTPS. |
| `uuid` | Derived | Client UUID registered with a BRP072C adapter. Derived from the host and key when left out. |
| `name` | `Daikin <host>` | Matter label, up to 32 bytes |
| `swing` | `both` | Louvre swing the unit supports: `both`, `vertical`, `horizontal` or `none` |
| `tls` | Automatic | Force HTTPS (`true`) or HTTP (`false`) |
| `port` | `443` / `80` | Adapter port |
| `poll_interval` | `30` | Top-level setting: seconds between status polls, 5 to 3600 |

With a `key` the bridge registers its client UUID with the adapter whenever the adapter refuses it, which also covers registrations lost to a power cut. Restart the bridge after editing the config.

### How Matter maps to the unit

| Matter | Daikin |
| --- | --- |
| Thermostat system mode Off | Power off |
| Auto, Cool, Heat, Dry, Fan Only | Power on in that mode |
| Heating and cooling set points | The unit's single set point, rounded to 0.5°C. Both Matter set points show it. |
| Local temperature | Indoor temperature |
| Fan speed 1 to 6 | Silence, then levels 1 to 5 |
| Fan mode Low, Medium, High, Auto | Level 1, level 3, level 5, automatic |
| Fan mode Off | Power off. Setting a fan speed turns the unit back on. |
| Rock up and down, left and right | Vertical and horizontal swing |

Switching mode uses the set point the unit remembers for that mode. Some units remember an offset rather than a temperature for auto mode, so those are given the current Matter set point when switched to auto.

### Outdoor temperature

A unit that reports an outdoor temperature also gets a separate temperature sensor device, named after the unit with " outdoor" added, such as "Lounge outdoor". The sensor appears the first time the unit gives a reading and stays from then on. A unit with no outdoor sensor never gets one.

Many units stop reporting the outdoor temperature while they're off. The sensor keeps showing the last reading for an hour, then shows no reading until the unit reports again. The sensor is reachable whenever its unit is. Units that share one outdoor unit each get their own sensor, all showing the same temperature.

### Matter endpoints and connectivity

Endpoint 0 is the Matter root and endpoint 1 is the bridge aggregator. On a fresh setup, the first two units use endpoints 2 and 3. The bridge keeps assigned endpoint numbers in Matter state across restarts and identifies each unit by name and address in its logs. A unit is identified by its `host` and `port`, so changing either adds it as a new device. Changing `swing` also replaces the device, because Matter fixes the swing options a fan advertises.

The bridge acknowledges a change once it has queued it for the unit, so a slow or offline unit never holds up the Matter controller. Each unit applies its changes in order. If the unit rejects a change or can't be reached, the bridge reverts the change in Matter and marks the unit unreachable.

A unit becomes reachable after its first successful poll or change. Three failed polls in a row, or a failed change, mark it unreachable. A successful poll or change restores reachability.

Every third failed poll in a row also replaces the unit's connection with a new one, with a new TLS session and adapter registration, so a unit recovers after a network outage the way it would after a restart. A unit that comes back is logged as reachable again.

The bridge watches each unit's worker. If one spends more than three minutes on a single step, such as waiting for the unit or for the Matter protocol lock, it logs the unit and the step, then exits so Docker restarts it. Requests time out long before that, so it only happens if something is stuck.

Each request takes about half a second because the adapters close the connection after every response, and HTTPS adapters are slow to complete a TLS handshake. A change makes two requests, because the adapter needs every setting on each write.

## Docker Compose

Run these commands on a Linux host on the same LAN as the Matter controller and Daikin units.

Compose mounts `./config.yaml` read-only and stores Matter state in `./matter-data/`. Host networking provides Matter UDP and multicast DNS. The container user needs read access to `config.yaml`.

Compose listens on the standard Matter port `5540`. [matter-manager](https://github.com/Crystal-Matter/matter-manager) gives each bridge its own port. Without it, every bridge on the host needs a different `MATTER_PORT` in `.env`, for example `MATTER_PORT=5541` when [tuya-matter](https://github.com/Crystal-Matter/tuya-matter) already uses `5540`.

After a host reboot, the bridge waits for a usable LAN address before advertising itself to Matter controllers.

Compose runs as UID and GID 1000 by default. To run as a different deployment account, set `MATTER_UID` and `MATTER_GID` in `.env` to that account's `id -u` and `id -g`.

Make sure the container user can write to `matter-data/` and any restored files before starting Compose. If you need to fix ownership, this command uses the default IDs.

```sh
sudo chown -R 1000:1000 ./matter-data/
```

Replace both numbers with the configured IDs if you changed them.

```sh
docker compose pull
docker compose up -d
docker compose logs -f daikin_ac-matter
```

To build locally, uncomment `build: .` in `docker-compose.yml` and run `docker compose up -d --build`.

Use the manual pairing code or QR payload printed on first start to add the bridge to your Matter controller. The bridge uses the Crystal Matter development attestation identity.

### Back up or move the bridge

Stop the bridge before backing up `matter-data/`. Copy that directory and `config.yaml` to the new host, then check ownership before starting Compose. Keep the backup private because it contains Matter pairing keys and the Daikin adapter keys.

### Publish the Docker image

Sign in to Docker Hub with access to `stakach/daikin_ac-matter`, then run the publish script.

```sh
docker login
./scripts/publish-image.sh
```

The script pulls the latest Crystal Alpine builder, builds statically linked binaries for `linux/amd64` and `linux/arm64`, and publishes both as `stakach/daikin_ac-matter:latest` with a scratch runtime.

## Run locally

Requires Crystal 1.22 or later and OpenSSL.

```sh
shards install
shards build daikin_ac-matter
bin/daikin_ac-matter
```

| Environment variable | Default |
| --- | --- |
| `DAIKIN_CONFIG_FILE` | `config.yaml` |
| `MATTER_STORAGE_FILE` | `data/daikin_ac-matter.yml` |
| `MATTER_PORT` | `5540` |
| `LOG_LEVEL` | `info`. The Matter library's own messages are shown from `warn` unless it's `debug` or `trace` |

## Development

```sh
shards install
shards build ameba
bin/ameba
crystal spec
```

The specs run against an in-process fake Daikin adapter.
