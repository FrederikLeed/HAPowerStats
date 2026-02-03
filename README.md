# hastats – Home Assistant Statistics Tool

PowerShell utility for querying, analyzing, and troubleshooting Home Assistant sensor data with spike detection, windowed statistics, and helper validation.

## Features

- **List Sensors** – Filter by device class or unit type (power, current, energy, etc.)
- **Window Statistics** – Analyze sensor readings within a specific time window (HH:mm to HH:mm)
- **Spike Detection** – Identify anomalous readings compared to median baseline with configurable sensitivity
- **Helper Validation** – Diagnose helper sensors by checking source entities for unknown/unavailable states
- **History Query** – Fetch raw historical data for any entity

## Installation

1. Ensure PowerShell 5.1+ is installed
2. Clone or download `hastats.ps1`
3. Set execution policy if needed:
   ```powershell
   Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
   ```

## Setup

### Authentication

Store your Home Assistant long-lived access token in an environment variable:

```powershell
$env:HA_TOKEN = "eyJhbGciOiJIUzI1NiIs..."
```

Or provide it when prompted.

### URL

By default, the script targets `http://homeassistant.local:8123`. Override with:

```powershell
.\hastats.ps1 -BaseUrl "http://192.168.1.100:8123" ...
```

## Usage

### List all current sensors

```powershell
.\hastats.ps1 -Mode ListCurrent
```

### List all power/energy sensors

```powershell
.\hastats.ps1 -Mode ListPower
```

### Analyze window (09:00 – 10:00 today)

```powershell
.\hastats.ps1 -Mode WindowStats `
  -EntityFilter "meter.*current|total_current$" `
  -StartTime "09:00" `
  -EndTime "10:00"
```

### Detect spikes in last 24 hours

```powershell
.\hastats.ps1 -Mode Spikes `
  -EntityFilter "total_current" `
  -StartHours 24 `
  -SpikeRatio 1.5
```

Output shows spike ratio (max ÷ median) and timestamp:

```
entity_id                              max  median ratio
---------                              ---  ------ -----
sensor.shelly3em63g3_b08184e0df70...  7.63 1.027  7.43
```

### Validate helper sources

```powershell
.\hastats.ps1 -Mode HelperCheck -HelperName "sensor.poe_w"
```

Output shows invalid/unknown source entities:

```
helper_name     : sensor.poe_w
helper_state    : 37.45
total_sources   : 24
invalid_sources : 1
invalid_entities: {sensor.switch_8_port_8_poe_power}
```

### Fetch raw history

```powershell
.\hastats.ps1 -Mode History -EntityId "sensor.all_current" -StartHours 24
```

## Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `-BaseUrl` | string | `http://homeassistant.local:8123` | Home Assistant instance URL |
| `-Token` | string | `$env:HA_TOKEN` | Long-lived access token |
| `-Mode` | string | `ListPower` | Query mode (see Modes section) |
| `-EntityFilter` | string | – | Regex filter for entity_id |
| `-DeviceClass` | string | – | Filter by device_class |
| `-StartHours` | int | `24` | Hours back from now |
| `-StartTime` | string | – | Local time window start (HH:mm) |
| `-EndTime` | string | – | Local time window end (HH:mm) |
| `-SpikeRatio` | decimal | `1.5` | Spike threshold (max ÷ median) |
| `-HelperName` | string | – | Helper entity name to validate |

## Examples

### Find all spikes > 2× baseline in current meters (48 hours)

```powershell
.\hastats.ps1 -Mode Spikes `
  -EntityFilter "meter_[01]_current|total_current" `
  -StartHours 48 `
  -SpikeRatio 2.0 | 
  Sort-Object ratio -Descending
```

### Check why a helper is showing "unknown"

```powershell
.\hastats.ps1 -Mode HelperCheck -HelperName "sensor.poe_w" |
  Select-Object invalid_entities
```

### Export window stats to CSV

```powershell
.\hastats.ps1 -Mode WindowStats `
  -EntityFilter "shelly.*_power" `
  -StartTime "10:00" `
  -EndTime "14:00" |
  Export-Csv -Path "stats.csv" -NoTypeInformation
```

## Troubleshooting

**"API Error: 401"** – Invalid or expired token. Get a new long-lived token from Home Assistant UI.

**Helper state is "unknown"** – Run:
```powershell
.\hastats.ps1 -Mode HelperCheck -HelperName "sensor.NAME"
```
Check `invalid_entities` list and verify those sensors are reporting valid values.

**No data in window** – Ensure window times are in HH:mm format (24-hour) and match your local timezone.

## Real-World Use Cases

- **Troubleshoot high power consumption** – Find spikes and correlate with devices
- **Validate new helpers** – Check aggregator sensors pull from correct sources
- **Debug energy tracking** – Verify meter readings during specific time windows
- **Monitor PoE load** – Track network device power draw trends

## License

MIT

## Author

Created for Home Assistant power monitoring and diagnostics.
