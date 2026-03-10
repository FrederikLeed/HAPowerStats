#Requires -Version 5.1
<#
.SYNOPSIS
    Home Assistant Statistics Tool - Query and analyze sensor data from Home Assistant.

.DESCRIPTION
    Queries Home Assistant API for entity states, history, and statistics.
    Supports filtering by device class, unit type, time ranges, and spike detection.

.EXAMPLE
	.\hastats.ps1 -Mode ListPower
	.\hastats.ps1 -Mode ListPoE
	.\hastats.ps1 -Mode Spikes -EntityFilter "meter_.*current" -StartHours 24 -SpikeRatio 1.5
	.\hastats.ps1 -Mode HelperCheck -HelperName "sensor.poe_w"
	.\hastats.ps1 -Mode WindowStats -EntityFilter "total_current" -StartTime "09:00" -EndTime "10:00"

.PARAMETER BaseUrl
    Home Assistant URL (default: http://homeassistant.local:8123)

.PARAMETER Token
    Long-lived access token (reads from $env:HA_TOKEN if not provided)

.PARAMETER Mode
    Query mode: ListPower, ListCurrent, Spikes, HelperCheck, WindowStats, History, Custom

.PARAMETER EntityFilter
    Regex filter for entity_id matching

.PARAMETER DeviceClass
    Filter by device_class (power, energy, current, etc)

.PARAMETER StartHours
    Hours back from now for history queries

.PARAMETER StartTime / EndTime
    Local time window (HH:mm format) for windowed stats

.PARAMETER SpikeRatio
    Spike detection threshold vs median (default: 1.5)
#>

param(
	[string]$BaseUrl = "http://homeassistant.local:8123",
	[string]$Token = $env:HA_TOKEN,
	[ValidateSet("ListPower", "ListCurrent", "ListPoE", "Spikes", "HelperCheck", "WindowStats", "History", "Custom")]
	[string]$Mode = "ListPower",
	[string]$EntityFilter,
	[string]$DeviceClass,
	[string]$EntityId,
	[int]$StartHours = 24,
	[string]$StartTime,
	[string]$EndTime,
	[decimal]$SpikeRatio = 1.5,
	[string]$HelperName,
	[string]$PoeFilter = "poe|power\s*over\s*ethernet|pwr",
	[switch]$UseStatistics,
	[switch]$ExportCsv
)

function Get-PlainTextToken {
	if ($Token) {
		return $Token
	}
	$secure = Read-Host "Enter Home Assistant long-lived access token" -AsSecureString
	$ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
	try {
		return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
	}
	finally {
		[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
	}
}

function Invoke-HAQuery {
	param(
		[string]$Uri,
		[hashtable]$Headers,
		[string]$Method = "Get"
	)
	try {
		Invoke-RestMethod -Method $Method -Uri $Uri -Headers $Headers -ErrorAction Stop
	}
	catch {
		Write-Error "API Error: $($_.Exception.Message)"
		return $null
	}
}

function Get-EntityHistory {
	param(
		[string]$Base,
		[hashtable]$Headers,
		[string]$EntityId,
		[datetime]$StartLocal,
		[datetime]$EndLocal
	)
	$startUtc = $StartLocal.ToUniversalTime().ToString("o")
	$startEsc = [uri]::EscapeDataString($startUtc)
	$uri = "$Base/api/history/period?start_time=$startEsc&filter_entity_id=$EntityId&minimal_response=true"
	
	$resp = Invoke-HAQuery -Uri $uri -Headers $Headers
	if (-not $resp -or -not $resp[0]) { return @() }
	
	# Parse and filter to window
	$resp[0] | ForEach-Object {
		if ($_.state -match '^[0-9\.,]+$') {
			$ts = [datetime]$_.last_changed
			if ($ts -ge $StartLocal -and $ts -le $EndLocal) {
				[pscustomobject]@{
					ts = $ts
					value = [double]($_.state -replace ',', '.')
				}
			}
		}
	} | Sort-Object ts
}

function Get-SpikeAnalysis {
	param(
		[array]$Points,
		[decimal]$Ratio
	)
	if ($Points.Count -lt 5) { return $null }
	
	$vals = $Points | Select-Object -ExpandProperty value | Sort-Object
	$median = $vals[[int]($vals.Count / 2)]
	$maxPoint = $Points | Sort-Object value -Descending | Select-Object -First 1
	$minVal = $vals[0]
	$avgVal = ($vals | Measure-Object -Average).Average
	
	if ($median -gt 0 -and $maxPoint.value -ge ($median * $Ratio)) {
		return [pscustomobject]@{
			min = [math]::Round($minVal, 3)
			avg = [math]::Round($avgVal, 3)
			max = [math]::Round($maxPoint.value, 3)
			max_time = $maxPoint.ts
			median = [math]::Round($median, 3)
			ratio = [math]::Round(($maxPoint.value / $median), 2)
			samples = $Points.Count
			is_spike = $true
		}
	}
	return [pscustomobject]@{
		min = [math]::Round($minVal, 3)
		avg = [math]::Round($avgVal, 3)
		max = [math]::Round($maxPoint.value, 3)
		max_time = $maxPoint.ts
		median = [math]::Round($median, 3)
		ratio = [math]::Round(($maxPoint.value / $median), 2)
		samples = $Points.Count
		is_spike = $false
	}
}

function Get-HelperValidation {
	param(
		[string]$Base,
		[hashtable]$Headers,
		[string]$HelperName
	)
	$state = Invoke-HAQuery -Uri "$Base/api/states/$HelperName" -Headers $Headers
	if (-not $state) { return }
	
	$sources = $state.attributes.entity_id
	$badSources = @()
	
	foreach ($eid in $sources) {
		$s = Invoke-HAQuery -Uri "$Base/api/states/$eid" -Headers $Headers
		if ($s.state -notmatch '^[0-9\.,]+$|^unavailable$|^unknown$') {
			if ($s.state -in @("unknown", "unavailable")) {
				$badSources += $eid
			}
		}
	}
	
	return [pscustomobject]@{
		helper_name = $HelperName
		helper_state = $state.state
		total_sources = $sources.Count
		invalid_sources = $badSources.Count
		invalid_entities = $badSources
		unit = $state.attributes.unit_of_measurement
		last_changed = $state.last_changed
	}
}

# ============ MAIN ============
$tokenPlain = Get-PlainTextToken
$base = $BaseUrl.TrimEnd("/")
$headers = @{ Authorization = "Bearer $tokenPlain"; "Content-Type" = "application/json" }

switch ($Mode) {
	"ListPower" {
		$states = Invoke-HAQuery -Uri "$base/api/states" -Headers $headers
		$states | Where-Object {
			$_.attributes.device_class -in @("power", "energy") -or
			($_.attributes.unit_of_measurement -match "W|kW|Wh|kWh")
		} | Sort-Object entity_id | Select-Object entity_id, state, @{n="unit";e={$_.attributes.unit_of_measurement}}, @{n="class";e={$_.attributes.device_class}}
	}
	
	"ListCurrent" {
		$states = Invoke-HAQuery -Uri "$base/api/states" -Headers $headers
		$states | Where-Object {
			$_.attributes.device_class -eq "current" -or
			($_.attributes.unit_of_measurement -eq "A") -or
			($_.entity_id -match "_current$")
		} | Sort-Object entity_id | Select-Object entity_id, state, @{n="unit";e={$_.attributes.unit_of_measurement}}
	}

	"ListPoE" {
		$states = Invoke-HAQuery -Uri "$base/api/states" -Headers $headers
		$states | Where-Object {
			(
				$_.entity_id -match $PoeFilter -or
				$_.attributes.friendly_name -match $PoeFilter
			) -and (
				$_.attributes.device_class -in @("power", "energy") -or
				($_.attributes.unit_of_measurement -match "W|kW|Wh|kWh")
			)
		} | Sort-Object entity_id | Select-Object entity_id, state, @{n="unit";e={$_.attributes.unit_of_measurement}}, @{n="class";e={$_.attributes.device_class}}, @{n="name";e={$_.attributes.friendly_name}}
	}
	
	"Spikes" {
		if (-not $EntityFilter) { Write-Error "Spikes mode requires -EntityFilter"; return }
		$states = Invoke-HAQuery -Uri "$base/api/states" -Headers $headers
		$entities = $states | Where-Object { $_.entity_id -match $EntityFilter } | Select-Object -ExpandProperty entity_id
		
		$startLocal = (Get-Date).Date.AddHours(-$StartHours)
		$endLocal = Get-Date
		$spikes = @()
		
		foreach ($eid in $entities) {
			$points = Get-EntityHistory -Base $base -Headers $headers -EntityId $eid -StartLocal $startLocal -EndLocal $endLocal
			if ($points.Count -ge 5) {
				$spike = Get-SpikeAnalysis -Points $points -Ratio $SpikeRatio
				if ($spike.is_spike) {
					$spike | Add-Member -NotePropertyName entity_id -NotePropertyValue $eid
					$spikes += $spike
				}
			}
		}
		$spikes | Sort-Object ratio -Descending
	}
	
	"WindowStats" {
		if (-not $EntityFilter) { Write-Error "WindowStats mode requires -EntityFilter"; return }
		if (-not $StartTime -or -not $EndTime) { Write-Error "WindowStats requires -StartTime and -EndTime (HH:mm format)"; return }
		
		$sh = [int]$StartTime.Split(':')[0]
		$sm = [int]$StartTime.Split(':')[1]
		$eh = [int]$EndTime.Split(':')[0]
		$em = [int]$EndTime.Split(':')[1]
		
		$startLocal = (Get-Date).Date.AddHours($sh).AddMinutes($sm)
		$endLocal = (Get-Date).Date.AddHours($eh).AddMinutes($em)
		
		$states = Invoke-HAQuery -Uri "$base/api/states" -Headers $headers
		$entities = $states | Where-Object { $_.entity_id -match $EntityFilter } | Sort-Object entity_id | Select-Object -ExpandProperty entity_id
		
		$results = @()
		foreach ($eid in $entities) {
			$points = Get-EntityHistory -Base $base -Headers $headers -EntityId $eid -StartLocal $startLocal -EndLocal $endLocal
			if ($points.Count -eq 0) { continue }
			
			$stats = Get-SpikeAnalysis -Points $points -Ratio $SpikeRatio
			$stats | Add-Member -NotePropertyName entity_id -NotePropertyValue $eid
			$results += $stats
		}
		$results | Sort-Object entity_id
	}
	
	"HelperCheck" {
		if (-not $HelperName) { Write-Error "HelperCheck requires -HelperName"; return }
		Get-HelperValidation -Base $base -Headers $headers -HelperName $HelperName
	}
	
	"History" {
		if (-not $EntityId) { Write-Error "History mode requires -EntityId"; return }
		$start = (Get-Date).ToUniversalTime().AddHours(-$StartHours).ToString("o")
		$startEsc = [uri]::EscapeDataString($start)
		$uri = "$base/api/history/period?start_time=$startEsc&filter_entity_id=$EntityId&minimal_response=true"
		Invoke-HAQuery -Uri $uri -Headers $headers
	}
	
	default {
		Write-Error "Unknown mode: $Mode"
	}
}
