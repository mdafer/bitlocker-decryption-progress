<#
.SYNOPSIS
    Monitors BitLocker encryption/decryption progress with dynamic polling intervals.

.DESCRIPTION
    Tracks BitLocker encryption or decryption progress on one or more drives, displaying
    real-time percentage, speed, and estimated time remaining. The polling interval
    automatically adjusts based on time remaining for optimal efficiency:
    - > 12 hours: poll every 5 minutes
    - > 4 hours: poll every 2 minutes
    - > 1 hour: poll every 60 seconds
    - > 10 minutes: poll every 30 seconds
    - Otherwise: poll every 10 seconds

.PARAMETER DriveLetters
    Comma-separated list of drive letters to monitor (e.g., 'D:' or 'D:,E:,F:')

.EXAMPLE
    .\BitLocker-Progress.ps1 -DriveLetters "D:"
    Monitors BitLocker progress on drive D:

.EXAMPLE
    .\BitLocker-Progress.ps1 -DriveLetters "D:,E:,F:"
    Monitors BitLocker progress on drives D:, E:, and F: simultaneously

.NOTES
    Requires administrative privileges to query BitLocker status using manage-bde.
#>

param(
    [Parameter(Mandatory=$true, HelpMessage="Comma-separated drive letters (e.g., 'D:' or 'D:,E:,F:')")]
    [string]$DriveLetters
)

# Parse drive letters
$drives = $DriveLetters -split ',' | ForEach-Object { $_.Trim() }

function Get-BitLockerPercentage($drive) {
    $status = manage-bde -status $drive 2>$null

    if (-not $status) { return $null }

    # Find the "Percentage Encrypted" in THIS drive's section only
    $line = $status | Where-Object { $_ -match "Percentage Encrypted" } | Select-Object -First 1

    if ($line) {
        return [double]($line -replace "[^\d\.]", "")
    }

    return $null
}

function Get-DynamicInterval($estimatedMinutesRemaining) {
    if ($estimatedMinutesRemaining -gt 720) {  # > 12 hours
        return 300  # 5 minutes
    } elseif ($estimatedMinutesRemaining -gt 240) {  # > 4 hours
        return 120  # 2 minutes
    } elseif ($estimatedMinutesRemaining -gt 60) {  # > 1 hour
        return 60   # 60 seconds
    } elseif ($estimatedMinutesRemaining -gt 10) {  # > 10 minutes
        return 30   # 30 seconds
    } else {
        return 10   # 10 seconds
    }
}

# Track data for each drive
$driveData = @{}
$startTime = Get-Date

foreach ($drive in $drives) {
    $startPercentage = Get-BitLockerPercentage $drive
    
    if ($null -eq $startPercentage) {
        Write-Host "Could not read BitLocker status for $drive - skipping"
        continue
    }
    
    $driveData[$drive] = @{
        StartPercentage = $startPercentage
        LastPercentage = $startPercentage
        Completed = $false
    }
    
    Write-Host ("{0:T} | {1} | {2:N1}% Encrypted | Speed: N/A (initial)" -f $startTime,$drive,$startPercentage)
}

if ($driveData.Count -eq 0) {
    Write-Host "No valid drives to monitor"
    exit
}

$interval = 10  # Initial interval

while ($true) {
    Start-Sleep -Seconds $interval

    $now = Get-Date
    $allCompleted = $true
    $minEstimatedMinutes = [double]::MaxValue

    foreach ($drive in $drives) {
        if (-not $driveData.ContainsKey($drive) -or $driveData[$drive].Completed) {
            continue
        }

        $allCompleted = $false
        $currPercentage = Get-BitLockerPercentage $drive

        if ($null -eq $currPercentage) {
            Write-Host "{0:T} | {1} | Could not read BitLocker status." -f $now,$drive
            continue
        }

        # Calculate cumulative speed
        $elapsedMinutes = ($now - $startTime).TotalMinutes
        $deltaTotal = $driveData[$drive].StartPercentage - $currPercentage
        $avgSpeed = if ($elapsedMinutes -gt 0) { $deltaTotal / $elapsedMinutes } else { 0 }

        # Estimate time remaining
        $remainingPercentage = $currPercentage
        if ($avgSpeed -gt 0) {
            $estimatedMinutesRemaining = $remainingPercentage / $avgSpeed
            
            # Track minimum estimated time for dynamic interval adjustment
            if ($estimatedMinutesRemaining -lt $minEstimatedMinutes) {
                $minEstimatedMinutes = $estimatedMinutesRemaining
            }
            
            $etaTime = $now.AddMinutes($estimatedMinutesRemaining).ToString("T")

            $hours = [math]::Floor($estimatedMinutesRemaining / 60)
            $minutes = [math]::Round($estimatedMinutesRemaining % 60)

            # Short, clean display for Write-Progress
            if ($hours -eq 0 -and $minutes -eq 0) {
                $timeLeft = "<1m"
            } elseif ($hours -eq 0) {
                $timeLeft = "{0}m" -f $minutes
            } elseif ($minutes -eq 0) {
                $timeLeft = "{0}h" -f $hours
            } else {
                $timeLeft = "{0}h {1}m" -f $hours, $minutes
            }
        } else {
            $etaTime = "Calculating..."
            $timeLeft = "Calculating..."
        }

        # Display progress
        $msg = "{0:T} | {1} | {2:N1}% Encrypted | Avg Speed: {3:N3}%/min | ETA: {4} | Time Left: {5}" -f $now,$drive,$currPercentage,$avgSpeed,$etaTime,$timeLeft
        Write-Host $msg
        Write-Progress -Activity "BitLocker on $drive" -Status $msg -PercentComplete (100 - $currPercentage) -Id ($drives.IndexOf($drive))

        if ($currPercentage -eq 0) {
            Write-Progress -Activity "BitLocker on $drive" -Completed -Status "Decryption complete!" -Id ($drives.IndexOf($drive))
            Write-Host "{0:T} | {1} | Decryption complete!" -f $now,$drive
            $driveData[$drive].Completed = $true
        }
        
        $driveData[$drive].LastPercentage = $currPercentage
    }

    if ($allCompleted) {
        Write-Host "All drives completed!"
        break
    }
    
    # Adjust interval based on the fastest-completing drive
    if ($minEstimatedMinutes -lt [double]::MaxValue) {
        $interval = Get-DynamicInterval $minEstimatedMinutes
    }
}