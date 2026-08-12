# sentinel_app — Air Quality Field App

> **Sentinel Labs** — the field app of a construction-site dust monitoring
> system, built under the **Startup for All (모두의 창업)** startup program.

Flutter app for a construction-site dust monitoring system. It pulls binary
measurement frames off an nRF5340 sensor node over BLE, stores them locally, and
renders daily / monthly reports backed by MongoDB.

<p align="center">
  <img src="docs/img/measurements-today.jpeg" width="215" alt="Measurement screen showing live PM2.5 and PM10 with an hourly chart and exceedance hours">
  <img src="docs/img/bluetooth-scan.jpeg" width="215" alt="Bluetooth scan listing every nearby device with the Sentinel node badged">
  <img src="docs/img/bluetooth-connecting.jpeg" width="215" alt="Connecting to the selected node over BLE">
  <img src="docs/img/sync-complete.jpeg" width="215" alt="Sync complete — new and duplicate record counts, and server upload status">
</p>

<p align="center"><sub>Measurements · scan · connect · sync — one full download, left to right.</sub></p>

## Data flow

```mermaid
flowchart LR
    subgraph NODE["nRF5340 nodes"]
        S["SEN54 · BMV080 · SHT40<br/>I2C, 1 Hz"] --> R["record every 60 s<br/>14 B wearable · 18 B stationary"]
        X["IWRL6432 radar<br/>people · dwell — stationary only"] -.-> R
        R --> F[("flash ring buffer<br/>24 h")]
    end

    subgraph APP["sentinel-app (phone)"]
        P["parse + CRC16<br/>reject bad frames"] --> L[("SQLite<br/>source of truth")]
        L --> V["measurements<br/>daily · monthly"]
        L --> Q["upload queue<br/>retries on failure"]
    end

    subgraph CLOUD["Cloud Run"]
        A["sentinel-api<br/>FastAPI"]
    end

    F -->|"BLE GATT notify<br/>SNTL frame"| P
    Q -->|"HTTPS + bearer key<br/>batch ≤ 1000"| A
    A -->|"upsert $setOnInsert"| M[("MongoDB Atlas<br/>unique device_id+seq")]
    M -->|"aggregate"| A
    A -->|"summary · series"| V

    style L stroke-width:3px
    style M stroke-width:3px
```

**The phone is the source of truth, not the server.** Frames land in SQLite
first; upload happens afterwards and is allowed to fail. On a site with no
signal nothing is lost — the batch is retried later. Every layer keys on
`(device_id, seq)`, so re-sending the same batch any number of times converges
to the same result.

### One sync, end to end

```mermaid
sequenceDiagram
    participant U as User
    participant App as sentinel-app
    participant N as Node
    participant API as sentinel-api
    participant DB as MongoDB

    U->>App: 기기 검색
    App->>N: BLE scan (all devices, node badged)
    U->>App: pick a node
    App->>App: lastSeq from SQLite
    App->>N: 0x01 + firstSeq (= lastSeq + 1)
    N-->>App: SNTL frame, chunked over notify
    App->>App: CRC16 check — bad frame is dropped whole
    App->>App: re-anchor timestamps if RTC_UNSET
    App->>App: INSERT OR IGNORE (device_id, seq)
    Note over App: saved. sync already counts as success

    App->>API: POST /v1/devices (upsert)
    App->>API: POST /v1/readings (batch)
    API->>DB: bulk upsert, $setOnInsert
    DB-->>API: inserted / duplicated
    API-->>App: counts
    Note over App,API: offline? stays queued, retried next time

    U->>App: 계측
    App->>API: GET /devices/{id}/summary
    API->>DB: aggregate — hourly buckets, exceedance
    DB-->>API: points
    API-->>App: one payload, whole screen
    Note over App: server unreachable → draw from SQLite,<br/>label it 오프라인
```

## Two screens

**계측 (Measurements)** — `오늘 / 일간 / 월간`.
Reads the server's aggregate first and falls back to SQLite when it can't. The
marker under the values says which one you are looking at, and how long ago the
reading was taken, so a stale screen doesn't pass for a live one. The monthly
report rolls hourly buckets into days for the exceedance count, threshold hours
and alert history.

The screen stacks two sections. **웨어러블** on top is the node a worker is
carrying — that person's own exposure. **거치형** below it is a fixed unit
watching one zone, so alongside PM it reports how many people are in that zone
and how long they stay. Scrolling past the wearable's chart lands on it. If no
stationary unit has ever synced the section simply isn't there, and if the
wearable has nothing for the day the stationary section still draws — the two
are independent, and hiding one behind the other's empty state was a bug.

**블루투스 (Bluetooth)** — scan, pick a node, download.
Every nearby BLE device is listed, not just ours — filtering by service UUID
looks identical to "the scan is broken" when the node firmware isn't advertising
yet. Sentinel nodes get a badge instead.

Thresholds follow Korean regulation: forecast grades from AirKorea, and
advisory / warning levels from the Clean Air Conservation Act — hourly mean at or
above the limit for **two consecutive hours**, which is why a single bad hour
does not raise an alert.

## Wire format (node → app)

The app writes a 5-byte command to the control characteristic and the node
answers with one frame over notifications. Little-endian throughout.

| | Bytes | Contents |
|---|---|---|
| Command | 5 | `0x01` + `uint32 firstSeq` — send every record with `seq >= firstSeq` |
| Header | 16 | `"SNTL"`, version, record size, record count, 8-byte device ID |
| Record | R × N | `seq` u32, `ts` u32, `pm25` u16, `pm10` u16, `flags` u8, `battery` u8 — plus `people` u16, `dwell` u16 when `R = 18` |
| Tail | 2 | CRC-16/CCITT-FALSE over everything before it |

`firstSeq` is **inclusive**. The app sends `lastSeq + 1`, and an app with nothing
stored sends `0` — treating it as exclusive would silently drop record 0 forever.

**The record size is what tells the two node kinds apart.** A wearable sends
14-byte records; a stationary unit has an mmWave radar next to its SEN54 and
sends 18, the extra four bytes being how many people are in the zone and how
long they have stayed on average. There is no device-kind field in the header —
only a stationary unit *can* report occupancy, so the length already says it.

Parser, CRC and tests: [`lib/data/packet.dart`](lib/data/packet.dart),
[`test/packet_test.dart`](test/packet_test.dart).

### Nothing is thrown away

A node without an RTC can't know the wall-clock time, so it stamps records with
its uptime counter and raises `RTC_UNSET (0x04)`. Those are not discarded — the
app re-anchors the counter against the receive time:

```
real_ts[i] = receivedAt − (maxCounter − counter[i])
```

and tags the result `ts_derived`. The flag stays set, so downstream still knows
the timestamp is derived rather than measured.

This assumes the newest record was taken just before the sync. Power the node
off and sync hours later and the whole batch shifts by that gap. Making it exact
needs the firmware to send its current counter alongside the records.

Air-quality records on a work site can end up as legal evidence, so dropping a
reading because its clock looked wrong is worse than keeping one with a
questionable timestamp. The server follows the same rule and tags
`ts_future` / `ts_stale` instead of rejecting.

## Running it

```bash
flutter run                       # SQLite only, seeds sample data
flutter run -d macos              # same app on the desktop, for fast UI work
```

Point it at a server with `--dart-define`. Supplying `API_BASE_URL` also turns
the sample-data seeding off:

```bash
flutter run \
  --dart-define=API_BASE_URL=https://your-service.run.app \
  --dart-define=API_KEY=...
```

No key is compiled into the source — `lib/config.dart` reads both from the
environment.

```bash
flutter test        # 68 tests
flutter analyze
```

## iOS note

The original design started at NFC: tap the node, get a handshake, then pull the
data over BLE. That path is still in the code
([`lib/services/nfc_service.dart`](lib/services/nfc_service.dart),
`SyncController.start`) but is **not wired into the build** — Core NFC needs an
entitlement that Apple only provisions for paid Developer Program accounts, and
attaching it breaks signing on a free Personal Team.

[`ios/Runner/Runner.entitlements`](ios/Runner/Runner.entitlements) has the
entitlement ready and explains how to switch it back on. Until then the app
connects over BLE only.

iOS also can't turn Bluetooth on from inside an app — that's Android-only. The
status card offers to open Settings instead.

## Related repositories

| Repo | What it is |
|---|---|
| [JeonJunYoung-hub/Sentinel-Labs-nRF5340-Wearable](https://github.com/JeonJunYoung-hub/Sentinel-Labs-nRF5340-Wearable) | Node firmware — SEN54 / BMV080 / SHT40 over I2C |
| [se-jung1/sentinel-api](https://github.com/se-jung1/sentinel-api) | FastAPI + MongoDB on Cloud Run |
