# sentinel_app — Air Quality Field App

Flutter app for a construction-site dust monitoring system. It pulls binary
measurement frames off an nRF5340 sensor node over BLE, stores them locally, and
renders daily / monthly reports backed by MongoDB.

<img src="docs/img/dashboard-today.jpeg" width="300" alt="Measurement screen showing live PM2.5 and PM10 from a node">

## Where this sits

```
 nRF5340 node          this app                  Cloud Run              Atlas
┌────────────┐  BLE   ┌─────────────────┐  HTTPS  ┌────────────┐        ┌───────┐
│ SEN54      │───────▶│ sentinel-app    │────────▶│ sentinel-  │───────▶│Mongo  │
│ BMV080     │  GATT  │ Flutter         │  Bearer │ api        │ upsert │  DB   │
│ SHT40      │ notify │ SQLite (source  │   key   │ FastAPI    │        │       │
│ 60 s/record│        │  of truth)      │         │            │        │       │
└────────────┘        └─────────────────┘         └────────────┘        └───────┘
      seq 0,1,2…          idempotent store           idempotent           unique
                          works offline               $setOnInsert      (device,seq)
```

**The phone is the source of truth, not the server.** Frames land in SQLite
first; upload happens afterwards and is allowed to fail. On a site with no
signal nothing is lost — the batch is retried later. Every layer keys on
`(device_id, seq)`, so re-sending the same batch any number of times converges
to the same result.

## Two screens

**계측 (Measurements)** — `오늘 / 일간 / 월간`.
Reads the server's aggregate first and falls back to SQLite when it can't. The
marker under the values says which one you are looking at, and how long ago the
reading was taken, so a stale screen doesn't pass for a live one. The monthly
report rolls hourly buckets into days for the exceedance count, threshold hours
and alert history.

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
| Record | 14 × N | `seq` u32, `ts` u32, `pm25` u16, `pm10` u16, `flags` u8, `battery` u8 |
| Tail | 2 | CRC-16/CCITT-FALSE over everything before it |

`firstSeq` is **inclusive**. The app sends `lastSeq + 1`, and an app with nothing
stored sends `0` — treating it as exclusive would silently drop record 0 forever.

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
flutter test        # 56 tests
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
| [JeonJunYoung-hub/nRF5340_Wearable](https://github.com/JeonJunYoung-hub/nRF5340_Wearable) | Node firmware — SEN54 / BMV080 / SHT40 over I2C |
| [se-jung1/sentinel-api](https://github.com/se-jung1/sentinel-api) | FastAPI + MongoDB on Cloud Run |
