[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$ProfilesPath = "Z:\FSLogixUPD\Profiles",
    
    [Parameter(Mandatory = $false)]
    [string]$FilePattern = "*.vhdx",
    
    [Parameter(Mandatory = $false)]
    [int]$DaysOldThreshold = 60,
    
    [Parameter(Mandatory = $false)]
    [switch]$RemoveDisabledUserDisks,
    
    [Parameter(Mandatory = $false)]
    [switch]$RemoveInactiveActiveUserDisks,
    
    [Parameter(Mandatory = $false)]
    [switch]$Force,
    
    [Parameter(Mandatory = $false)]
    [switch]$WhatIf
)

#region Configuration
# Script parameters are now handled via param block above
# Default values are set in the parameter declarations
#endregion

#region Functions
function Get-DisabledUsersHashTable {
    <#
    .SYNOPSIS
    Creates a hash table of disabled users for high-performance lookups
    .DESCRIPTION
    Retrieves all disabled AD users and creates a hash table with multiple key formats
    for efficient matching against profile disk paths
    .OUTPUTS
    Hashtable with disabled user identifiers as keys
    #>
    
    try {
        Write-Host "Retrieving disabled users from Active Directory..." -ForegroundColor Yellow
        
        # Get all disabled users with required properties including SID
        $disabledUsers = Get-ADUser -Filter {Enabled -eq $false} -Properties UserPrincipalName, SamAccountName, DisplayName, SID
        
        # Create hash table for O(1) lookup performance
        $disabledUsersHash = @{}
        
        foreach ($user in $disabledUsers) {
            # Add multiple key formats for flexible matching
            if ($user.SamAccountName) {
                $disabledUsersHash[$user.SamAccountName] = $user
            }
            if ($user.UserPrincipalName) {
                $disabledUsersHash[$user.UserPrincipalName] = $user
                # Also add just the username part before @
                $usernamePart = $user.UserPrincipalName.Split('@')[0]
                $disabledUsersHash[$usernamePart] = $user
            }
            if ($user.DisplayName) {
                $disabledUsersHash[$user.DisplayName] = $user
            }
            # Add SID as a key for direct SID matching
            if ($user.SID) {
                $disabledUsersHash[$user.SID.Value] = $user
            }
        }
        
        Write-Host "Created hash table with $($disabledUsers.Count) disabled users and $($disabledUsersHash.Count) lookup keys" -ForegroundColor Green
        return $disabledUsersHash
    }
    catch {
        Write-Error "Failed to retrieve disabled users: $($_.Exception.Message)"
        throw
    }
}

function Get-ProfileDiskReport {
    <#
    .SYNOPSIS
    Generates a comprehensive report of FSLogix profile disks
    .DESCRIPTION
    Scans the specified path for profile disks and categorizes them by user status
    .PARAMETER ProfilesPath
    Path to search for profile disks
    .PARAMETER FilePattern
    File pattern to match (default: *.vhdx)
    .PARAMETER DisabledUsersHash
    Hash table of disabled users for lookup
    .OUTPUTS
    PSCustomObject with categorized disk information
    #>
    
    param(
        [string]$ProfilesPath,
        [string]$FilePattern = "*.vhdx",
        [hashtable]$DisabledUsersHash
    )
    
    try {
        Write-Host "Scanning for profile disks in: $ProfilesPath" -ForegroundColor Yellow
        
        if (-not (Test-Path $ProfilesPath)) {
            throw "Profile path does not exist: $ProfilesPath"
        }
        
        # Get all profile disk files
        $profileDisks = Get-ChildItem -Path $ProfilesPath -Filter $FilePattern -Recurse -ErrorAction SilentlyContinue
        
        if (-not $profileDisks) {
            Write-Warning "No profile disks found matching pattern: $FilePattern"
            return @{
                AllDisks = @()
                DisabledUserDisks = @()
                ActiveUserDisks = @()
                UnknownUserDisks = @()
                Summary = @{
                    TotalDisks = 0
                    DisabledUserDisks = 0
                    ActiveUserDisks = 0
                    UnknownUserDisks = 0
                }
            }
        }
        
        Write-Host "Found $($profileDisks.Count) profile disks to analyze" -ForegroundColor Green
        
        # Initialize categorized collections
        $allDisks = @()
        $disabledUserDisks = @()
        $activeUserDisks = @()
        $unknownUserDisks = @()
        
        foreach ($disk in $profileDisks) {
            try {
                # Extract folder name dynamically from the directory containing the disk
                # Use the Directory property to get the folder path, then extract the folder name
                $folderPath = $disk.Directory.FullName
                $folderName = Split-Path -Path $folderPath -Leaf
                
                # Parse folder name to extract user identifiers
                # Expected format: [prefix]_[username]_[SID] or similar variations
                $extractedUsername = $null
                $extractedSID = $null
                
                # Use regex to extract SID (S-1-5-21-...)
                if ($folderName -match '(S-1-5-21-\d+-\d+-\d+-\d+)') {
                    $extractedSID = $matches[1]
                }
                
                # Extract username by removing common prefixes and SID
                $cleanFolderName = $folderName
                if ($extractedSID) {
                    $cleanFolderName = $cleanFolderName.Replace("_$extractedSID", "")
                }
                
                # Remove common prefixes
                $cleanFolderName = $cleanFolderName -replace '^(0backup_|backup_|old_|archive_)', ''
                
                # The remaining part should be the username
                $extractedUsername = $cleanFolderName
                
                # Calculate size in GB
                $sizeInGB = [Math]::Round($disk.Length / 1GB, 2)
                
                # Create base disk object
                $diskObject = [PSCustomObject]@{
                    ProfileDiskPath = $disk.FullName
                    User = $extractedUsername
                    FolderName = $folderName
                    ExtractedSID = $extractedSID
                    Size = $sizeInGB
                    LastWriteTime = $disk.LastWriteTime
                    DaysOld = [Math]::Round(((Get-Date) - ($disk.LastWriteTime)).TotalDays, 1)
                    UserStatus = "Unknown"
                    ADUser = $null
                }
                
                # Try multiple lookup strategies for disabled users (O(1) performance)
                $matchedUser = $null
                $lookupKeys = @()
                
                # Add potential lookup keys
                if ($extractedUsername) { $lookupKeys += $extractedUsername }
                if ($extractedSID) { $lookupKeys += $extractedSID }
                if ($folderName) { $lookupKeys += $folderName }
                
                # Try each lookup key
                foreach ($key in $lookupKeys) {
                    if ($DisabledUsersHash.ContainsKey($key)) {
                        $matchedUser = $DisabledUsersHash[$key]
                        $diskObject.UserStatus = "Disabled"
                        $diskObject.ADUser = $matchedUser
                        $disabledUserDisks += $diskObject
                        break
                    }
                }
                
                # If not found in disabled users, try to find active user
                if (-not $matchedUser) {
                    foreach ($key in $lookupKeys) {
                        try {
                            $adUser = Get-ADUser -Identity $key -ErrorAction SilentlyContinue
                            if ($adUser) {
                                $diskObject.UserStatus = "Active"
                                $diskObject.ADUser = $adUser
                                $activeUserDisks += $diskObject
                                $matchedUser = $adUser
                                break
                            }
                        }
                        catch {
                            # Continue to next key
                        }
                    }
                }
                
                # If still no match, classify as unknown
                if (-not $matchedUser) {
                    $diskObject.UserStatus = "Unknown"
                    $unknownUserDisks += $diskObject
                }
                
                $allDisks += $diskObject
            }
            catch {
                Write-Warning "Failed to process disk: $($disk.FullName) - $($_.Exception.Message)"
            }
        }
        
        # Return categorized results
        return @{
            AllDisks = $allDisks
            DisabledUserDisks = $disabledUserDisks
            ActiveUserDisks = $activeUserDisks
            UnknownUserDisks = $unknownUserDisks
            Summary = @{
                TotalDisks = $allDisks.Count
                DisabledUserDisks = $disabledUserDisks.Count
                ActiveUserDisks = $activeUserDisks.Count
                UnknownUserDisks = $unknownUserDisks.Count
                TotalSizeGB = [Math]::Round(($allDisks | Measure-Object -Property Size -Sum).Sum, 2)
                DisabledUserSizeGB = [Math]::Round(($disabledUserDisks | Measure-Object -Property Size -Sum).Sum, 2)
            }
        }
    }
    catch {
        Write-Error "Failed to generate profile disk report: $($_.Exception.Message)"
        throw
    }
}

function Show-ProfileDiskSummary {
    <#
    .SYNOPSIS
    Displays a formatted summary of profile disk analysis
    .PARAMETER ReportData
    The report data object from Get-ProfileDiskReport
    #>
    
    param(
        [hashtable]$ReportData
    )
    
    Write-Host "`n" -NoNewline
    Write-Host "=== FSLogix Profile Disk Analysis Summary ===" -ForegroundColor Cyan
    Write-Host "Total Profile Disks: $($ReportData.Summary.TotalDisks)" -ForegroundColor White
    Write-Host "Total Size: $($ReportData.Summary.TotalSizeGB) GB" -ForegroundColor White
    Write-Host ""
    Write-Host "Disabled User Disks: $($ReportData.Summary.DisabledUserDisks)" -ForegroundColor Red
    Write-Host "Disabled User Size: $($ReportData.Summary.DisabledUserSizeGB) GB" -ForegroundColor Red
    Write-Host ""
    Write-Host "Active User Disks: $($ReportData.Summary.ActiveUserDisks)" -ForegroundColor Green
    Write-Host "Unknown User Disks: $($ReportData.Summary.UnknownUserDisks)" -ForegroundColor Yellow
    Write-Host "=============================================" -ForegroundColor Cyan
}

function Export-DisabledUserDisks {
    <#
    .SYNOPSIS
    Exports disabled user disks to CSV for further analysis
    .PARAMETER DisabledUserDisks
    Array of disk objects belonging to disabled users
    .PARAMETER OutputPath
    Path to save the CSV file
    #>
    
    param(
        [array]$DisabledUserDisks,
        [string]$OutputPath = "DisabledUserDisks_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
    )
    
    try {
        if ($DisabledUserDisks.Count -eq 0) {
            Write-Host "No disabled user disks to export" -ForegroundColor Yellow
            return
        }
        
        $exportData = $DisabledUserDisks | Select-Object ProfileDiskPath, User, Size, LastWriteTime, DaysOld, 
            @{Name='UserPrincipalName'; Expression={$_.ADUser.UserPrincipalName}},
            @{Name='SamAccountName'; Expression={$_.ADUser.SamAccountName}},
            @{Name='DisplayName'; Expression={$_.ADUser.DisplayName}}
        
        $exportData | Export-Csv -Path $OutputPath -NoTypeInformation
        Write-Host "Exported $($DisabledUserDisks.Count) disabled user disks to: $OutputPath" -ForegroundColor Green
    }
    catch {
        Write-Error "Failed to export disabled user disks: $($_.Exception.Message)"
    }
}

function Remove-DisabledUserDisks {
    <#
    .SYNOPSIS
    Removes ALL profile disks for disabled users regardless of age
    .DESCRIPTION
    Removes profile disks for disabled users without age restrictions since
    disabled users should not have active profile disks
    .PARAMETER DisabledUserDisks
    Array of disk objects belonging to disabled users
    .PARAMETER WhatIf
    Show what would be removed without actually removing
    #>
    
    param(
        [array]$DisabledUserDisks,
        [switch]$WhatIf
    )
    
    try {
        if ($DisabledUserDisks.Count -eq 0) {
            Write-Host "No disabled user disks found" -ForegroundColor Yellow
            return
        }
        
        $totalSizeGB = [Math]::Round(($DisabledUserDisks | Measure-Object -Property Size -Sum).Sum, 2)
        
        if ($WhatIf) {
            Write-Host "Would remove ALL $($DisabledUserDisks.Count) disks ($totalSizeGB GB) for disabled users:" -ForegroundColor Yellow
            $DisabledUserDisks | Select-Object User, ProfileDiskPath, Size, DaysOld | Format-Table -AutoSize
        }
        else {
            Write-Host "Removing ALL $($DisabledUserDisks.Count) disks ($totalSizeGB GB) for disabled users..." -ForegroundColor Red
            
            foreach ($disk in $DisabledUserDisks) {
                try {
                    Remove-Item -Path $disk.ProfileDiskPath -Force
                    Write-Host "Removed: $($disk.ProfileDiskPath)" -ForegroundColor Green
                }
                catch {
                    Write-Error "Failed to remove: $($disk.ProfileDiskPath) - $($_.Exception.Message)"
                }
            }
        }
    }
    catch {
        Write-Error "Failed to remove disabled user disks: $($_.Exception.Message)"
    }
}

function Remove-InactiveActiveUserDisks {
    <#
    .SYNOPSIS
    Removes profile disks for active users that are inactive beyond specified threshold
    .DESCRIPTION
    Removes profile disks for active users whose disks are older than the specified
    threshold, indicating they haven't been used recently
    .PARAMETER ActiveUserDisks
    Array of disk objects belonging to active users
    .PARAMETER DaysOldThreshold
    Number of days old before disk is considered for removal (default: 60)
    .PARAMETER WhatIf
    Show what would be removed without actually removing
    #>
    
    param(
        [array]$ActiveUserDisks,
        [int]$DaysOldThreshold = 60,
        [switch]$WhatIf
    )
    
    try {
        $disksToRemove = $ActiveUserDisks | Where-Object {$_.DaysOld -gt $DaysOldThreshold}
        
        if ($disksToRemove.Count -eq 0) {
            Write-Host "No active user disks older than $DaysOldThreshold days found" -ForegroundColor Yellow
            return
        }
        
        $totalSizeGB = [Math]::Round(($disksToRemove | Measure-Object -Property Size -Sum).Sum, 2)
        
        if ($WhatIf) {
            Write-Host "Would remove $($disksToRemove.Count) inactive disks ($totalSizeGB GB) for active users older than $DaysOldThreshold days:" -ForegroundColor Yellow
            $disksToRemove | Select-Object User, ProfileDiskPath, Size, DaysOld, 
                @{Name='UPN'; Expression={$_.ADUser.UserPrincipalName}} | Format-Table -AutoSize
        }
        else {
            Write-Host "Removing $($disksToRemove.Count) inactive disks ($totalSizeGB GB) for active users older than $DaysOldThreshold days..." -ForegroundColor Red
            
            foreach ($disk in $disksToRemove) {
                try {
                    Remove-Item -Path $disk.ProfileDiskPath -Force
                    Write-Host "Removed: $($disk.ProfileDiskPath)" -ForegroundColor Green
                }
                catch {
                    Write-Error "Failed to remove: $($disk.ProfileDiskPath) - $($_.Exception.Message)"
                }
            }
        }
    }
    catch {
        Write-Error "Failed to remove inactive active user disks: $($_.Exception.Message)"
    }
}
#endregion

#region Main Execution
try {
    Write-Host "Starting FSLogix Profile Disk Analysis..." -ForegroundColor Cyan
    
    # Set location to profiles path
    if (Test-Path $profilesPath) {
        Set-Location $profilesPath
    }
    else {
        Write-Error "Profiles path does not exist: $profilesPath"
        exit 1
    }
    
    # Step 1: Create high-performance hash table of disabled users
    $disabledUsersHash = Get-DisabledUsersHashTable
    
    # Step 2: Generate comprehensive profile disk report
    $reportData = Get-ProfileDiskReport -ProfilesPath $profilesPath -FilePattern $filePattern -DisabledUsersHash $disabledUsersHash
    
    # Step 3: Display summary
    Show-ProfileDiskSummary -ReportData $reportData
    
    # Step 4: Display detailed information and handle cleanup operations
    $hasCleanupOperations = $false
    
    # Show disabled user disks in detail
    if ($reportData.DisabledUserDisks.Count -gt 0) {
        Write-Host "`nDisabled User Disks Details:" -ForegroundColor Red
        $reportData.DisabledUserDisks | Sort-Object DaysOld -Descending | 
            Select-Object User, Size, DaysOld, LastWriteTime, 
                @{Name='UPN'; Expression={$_.ADUser.UserPrincipalName}} | 
            Format-Table -AutoSize
        
        # Export to CSV
        Export-DisabledUserDisks -DisabledUserDisks $reportData.DisabledUserDisks
        
        $hasCleanupOperations = $true
    }
    else {
        Write-Host "No profile disks found for disabled users" -ForegroundColor Green
    }
    
    # Show inactive active user disks in detail
    $inactiveActiveDisks = $reportData.ActiveUserDisks | Where-Object {$_.DaysOld -gt $DaysOldThreshold}
    if ($inactiveActiveDisks.Count -gt 0) {
        Write-Host "`nInactive Active User Disks (older than $DaysOldThreshold days):" -ForegroundColor Yellow
        $inactiveActiveDisks | Sort-Object DaysOld -Descending | 
            Select-Object User, Size, DaysOld, LastWriteTime, 
                @{Name='UPN'; Expression={$_.ADUser.UserPrincipalName}} | 
            Format-Table -AutoSize
        
        $hasCleanupOperations = $true
    }
    else {
        Write-Host "No inactive active user disks found (older than $DaysOldThreshold days)" -ForegroundColor Green
    }
    
    # Handle cleanup operations based on parameters
    if ($hasCleanupOperations) {
        $performCleanup = $false
        
        # Check if cleanup operations are requested via parameters
        if ($RemoveDisabledUserDisks -or $RemoveInactiveActiveUserDisks) {
            if ($Force) {
                $performCleanup = $true
                Write-Host "`nForce parameter specified - proceeding with cleanup operations..." -ForegroundColor Red
            }
            else {
                # Show what would be removed
                if ($RemoveDisabledUserDisks -and $reportData.DisabledUserDisks.Count -gt 0) {
                    Write-Host "`nWould remove disabled user disks:" -ForegroundColor Yellow
                    Remove-DisabledUserDisks -DisabledUserDisks $reportData.DisabledUserDisks -WhatIf
                }
                
                if ($RemoveInactiveActiveUserDisks -and $inactiveActiveDisks.Count -gt 0) {
                    Write-Host "`nWould remove inactive active user disks:" -ForegroundColor Yellow
                    Remove-InactiveActiveUserDisks -ActiveUserDisks $inactiveActiveDisks -DaysOldThreshold $DaysOldThreshold -WhatIf
                }
                
                # Ask for confirmation
                $confirmation = Read-Host "`nDo you want to proceed with the cleanup operations? (Y/N)"
                if ($confirmation -eq 'Y' -or $confirmation -eq 'y') {
                    $performCleanup = $true
                }
            }
        }
        else {
            # Default behavior: show what would be removed and ask for confirmation
            if ($reportData.DisabledUserDisks.Count -gt 0) {
                Write-Host "`nWould remove disabled user disks:" -ForegroundColor Yellow
                Remove-DisabledUserDisks -DisabledUserDisks $reportData.DisabledUserDisks -WhatIf
            }
            
            if ($inactiveActiveDisks.Count -gt 0) {
                Write-Host "`nWould remove inactive active user disks:" -ForegroundColor Yellow
                Remove-InactiveActiveUserDisks -ActiveUserDisks $inactiveActiveDisks -DaysOldThreshold $DaysOldThreshold -WhatIf
            }
            
            if ($reportData.DisabledUserDisks.Count -gt 0 -or $inactiveActiveDisks.Count -gt 0) {
                $confirmation = Read-Host "`nDo you want to proceed with the cleanup operations? (Y/N)"
                if ($confirmation -eq 'Y' -or $confirmation -eq 'y') {
                    $performCleanup = $true
                }
            }
        }
        
        # Perform cleanup if confirmed
        if ($performCleanup) {
            if ($WhatIf) {
                Write-Host "`nWhatIf mode - no actual cleanup performed" -ForegroundColor Yellow
            }
            else {
                Write-Host "`nPerforming cleanup operations..." -ForegroundColor Red
                
                if ($RemoveDisabledUserDisks -or (-not $RemoveDisabledUserDisks -and -not $RemoveInactiveActiveUserDisks)) {
                    if ($reportData.DisabledUserDisks.Count -gt 0) {
                        Remove-DisabledUserDisks -DisabledUserDisks $reportData.DisabledUserDisks
                    }
                }
                
                if ($RemoveInactiveActiveUserDisks -or (-not $RemoveDisabledUserDisks -and -not $RemoveInactiveActiveUserDisks)) {
                    if ($inactiveActiveDisks.Count -gt 0) {
                        Remove-InactiveActiveUserDisks -ActiveUserDisks $inactiveActiveDisks -DaysOldThreshold $DaysOldThreshold
                    }
                }
            }
        }
        else {
            Write-Host "`nCleanup operations cancelled by user" -ForegroundColor Yellow
        }
    }
    
    # Store results in global variable for further analysis
    $global:ProfileDiskReport = $reportData
    
    Write-Host "`nAnalysis complete. Results stored in `$global:ProfileDiskReport variable" -ForegroundColor Cyan
}
catch {
    Write-Error "Script execution failed: $($_.Exception.Message)"
    exit 1
}
#endregion