# FSLogix Profile Disk Analysis and Cleanup

A comprehensive PowerShell script for analyzing and cleaning up FSLogix profile disks in enterprise environments. This script identifies profile disks belonging to disabled users and inactive active users, providing detailed reporting and automated cleanup capabilities.

## Features

- **Comprehensive Analysis**: Scans FSLogix profile directories and categorizes disks by user status
- **High-Performance Lookups**: Uses hash tables for O(1) performance when matching disabled users
- **Flexible Cleanup Options**: Separate controls for disabled user disks and inactive active user disks
- **Safety Features**: WhatIf mode and confirmation prompts to prevent accidental deletions
- **Detailed Reporting**: CSV export and formatted console output
- **Robust Error Handling**: Comprehensive try-catch blocks and error reporting

## Prerequisites

- **PowerShell 5.1 or later** (PowerShell 7+ recommended)
- **Active Directory PowerShell Module** (`RSAT-AD-PowerShell` feature)
- **Domain-joined computer** with access to Active Directory
- **Read permissions** on FSLogix profile directories
- **Write permissions** on FSLogix profile directories (for cleanup operations)

## Installation

1. Download the `ProfileReport.ps1` script to your local machine
2. Ensure you have the Active Directory PowerShell module installed:
   ```powershell
   Get-WindowsFeature RSAT-AD-PowerShell
   ```
3. If not installed, add the feature:
   ```powershell
   Add-WindowsFeature RSAT-AD-PowerShell
   ```

## Usage

### Basic Usage

Run the script with default settings to analyze profile disks:

```powershell
.\ProfileReport.ps1
```

This will:
- Scan the default profile path (`Z:\FSLogixUPD\Profiles`)
- Display a summary of all profile disks
- Show detailed information about disabled user disks and inactive active user disks
- Export disabled user disks to CSV
- Prompt for confirmation before performing any cleanup operations

### Advanced Usage

#### Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `ProfilesPath` | String | `"Z:\FSLogixUPD\Profiles"` | Path to FSLogix profile directory |
| `FilePattern` | String | `"*.vhdx"` | File pattern to match profile disks |
| `DaysOldThreshold` | Int | `60` | Days threshold for inactive active user disks |
| `RemoveDisabledUserDisks` | Switch | `$false` | Remove ALL disabled user disks |
| `RemoveInactiveActiveUserDisks` | Switch | `$false` | Remove inactive active user disks |
| `Force` | Switch | `$false` | Bypass confirmation prompts |
| `WhatIf` | Switch | `$false` | Show what would be done without doing it |

#### Examples

**1. Analyze with custom path and threshold:**
```powershell
.\ProfileReport.ps1 -ProfilesPath "D:\FSLogix\Profiles" -DaysOldThreshold 90
```

**2. Show what would be removed without doing it:**
```powershell
.\ProfileReport.ps1 -WhatIf
```

**3. Remove only disabled user disks with confirmation:**
```powershell
.\ProfileReport.ps1 -RemoveDisabledUserDisks
```

**4. Remove only inactive active user disks with custom threshold:**
```powershell
.\ProfileReport.ps1 -RemoveInactiveActiveUserDisks -DaysOldThreshold 30
```

**5. Remove both types with force (no confirmation):**
```powershell
.\ProfileReport.ps1 -RemoveDisabledUserDisks -RemoveInactiveActiveUserDisks -Force
```

**6. Complete cleanup with custom settings:**
```powershell
.\ProfileReport.ps1 -ProfilesPath "E:\Profiles" -DaysOldThreshold 45 -RemoveDisabledUserDisks -RemoveInactiveActiveUserDisks -Force
```

**7. Preview cleanup operations:**
```powershell
.\ProfileReport.ps1 -RemoveDisabledUserDisks -RemoveInactiveActiveUserDisks -WhatIf
```

## Output

### Console Output

The script provides color-coded console output:

- **Cyan**: Section headers and summary information
- **Green**: Success messages and active user information
- **Yellow**: Warnings and inactive disk information
- **Red**: Disabled user information and deletion operations
- **White**: General information

### CSV Export

Disabled user disks are automatically exported to a timestamped CSV file:
- `DisabledUserDisks_YYYYMMDD_HHMMSS.csv`
- Contains: ProfileDiskPath, User, Size, LastWriteTime, DaysOld, UserPrincipalName, SamAccountName, DisplayName

### Global Variable

Results are stored in `$global:ProfileDiskReport` for further analysis in the PowerShell session.

## Cleanup Logic

### Disabled User Disks
- **Removal**: ALL disabled user disks are removed regardless of age
- **Rationale**: Disabled users should not have active profile disks
- **Safety**: Confirmation prompt unless `-Force` is specified

### Inactive Active User Disks
- **Removal**: Only disks older than the specified threshold (default: 60 days)
- **Rationale**: Active users who haven't accessed their profiles recently
- **Safety**: Confirmation prompt unless `-Force` is specified

## Safety Features

1. **WhatIf Mode**: Use `-WhatIf` to preview operations without executing them
2. **Confirmation Prompts**: Default behavior asks for confirmation before deletion
3. **Force Parameter**: Use `-Force` to bypass confirmation prompts
4. **Error Handling**: Comprehensive error handling with detailed error messages
5. **Logging**: All operations are logged to console with timestamps

## Troubleshooting

### Common Issues

**1. "Failed to retrieve disabled users"**
- Ensure you're running on a domain-joined computer
- Verify Active Directory PowerShell module is installed
- Check your account has read permissions to Active Directory

**2. "Profile path does not exist"**
- Verify the `ProfilesPath` parameter points to a valid directory
- Check network connectivity if using UNC paths
- Ensure you have read permissions to the directory

**3. "Access denied" during cleanup**
- Ensure you have write permissions to the profile directory
- Run PowerShell as Administrator if needed
- Check file system permissions

**4. "No profile disks found"**
- Verify the `FilePattern` parameter matches your disk files
- Check that the profile directory contains `.vhdx` files
- Ensure the path is correct

### Performance Considerations

- **Large Environments**: The script uses hash tables for O(1) lookups, making it efficient for large numbers of users
- **Network Paths**: Consider running the script on a server close to the profile storage for better performance
- **Memory Usage**: For very large environments, consider processing in batches

## Best Practices

1. **Always test with `-WhatIf` first** in production environments
2. **Backup critical data** before running cleanup operations
3. **Run during maintenance windows** to minimize user impact
4. **Monitor disk space** before and after cleanup operations
5. **Document your cleanup policies** and thresholds
6. **Regular scheduling** - consider running this script regularly as a scheduled task

## Version History

- **v1.0**: Initial release with basic analysis and cleanup functionality
- **v1.1**: Added parameter support and enhanced safety features
- **v1.2**: Improved error handling and performance optimizations

## Contributing

This script is designed for enterprise environments. When contributing:

1. Follow PowerShell best practices
2. Maintain comprehensive error handling
3. Add appropriate documentation
4. Test thoroughly in non-production environments

## License

This script is provided as-is for enterprise use. Please ensure compliance with your organization's policies and procedures.

## Support

For issues or questions:
1. Check the troubleshooting section above
2. Review the console output for specific error messages
3. Ensure all prerequisites are met
4. Test with `-WhatIf` mode first

---

**Important**: This script performs file deletion operations. Always test in a non-production environment first and ensure you have proper backups before running cleanup operations. 