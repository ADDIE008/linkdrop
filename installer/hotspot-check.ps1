# Run this on the PC while it is on the phone's hotspot and LinkDrop is open.
# It needs no internet. It records the network, then watches for two minutes
# for the phone reaching LinkDrop, and writes it all to hotspot-check.txt.
$report = Join-Path (Split-Path $PSScriptRoot) 'hotspot-check.txt'
function Add-Line($text) { Write-Host $text; Add-Content $report $text }

Set-Content $report "LinkDrop hotspot check, $(Get-Date)"
foreach ($network in Get-NetIPConfiguration | Where-Object { $_.NetAdapter.Status -eq 'Up' }) {
    Add-Line "$($network.InterfaceAlias): network=$($network.NetProfile.Name) pc=$($network.IPv4Address.IPAddress) phone=$($network.IPv4DefaultGateway.NextHop)"
}
$listening = Get-NetTCPConnection -LocalPort 53317 -State Listen -ErrorAction SilentlyContinue
Add-Line "LinkDrop listening: $([bool]$listening)"

Add-Line ''
Write-Host 'NOW: in LinkDrop click Pair a device, then New code, and scan it with the phone.' -ForegroundColor Yellow
Write-Host 'Watching for 2 minutes...'
$seen = @{}
$end = (Get-Date).AddMinutes(2)
while ((Get-Date) -lt $end) {
    Get-NetTCPConnection -LocalPort 53317 -ErrorAction SilentlyContinue |
        Where-Object State -ne 'Listen' |
        ForEach-Object {
            $key = "$($_.RemoteAddress) $($_.State)"
            if (-not $seen[$key]) {
                $seen[$key] = $true
                Add-Line "$(Get-Date -Format T) from $key"
            }
        }
    Start-Sleep -Milliseconds 250
}
if (-not $seen.Count) { Add-Line 'Nothing from the phone reached LinkDrop.' }
Add-Line 'Done.'
