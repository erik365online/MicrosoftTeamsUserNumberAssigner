# Teams User Number Assigner (TDR-UNA)

TDR-UNA is a small PowerShell-based Windows tool intended to help Microsoft Teams administrators enable users for Direct Routing. Its graphical interface helps an administrator find an eligible user, assign or remove a phone number, and configure that user's voice routing policy, calling policy, and tenant dial plan. It is designed for administration of one selected user at a time, not bulk assignment.

![Teams User Number Assigner 2026 interface](TDR-UNA-2026.png)

## Requirements

- Windows 11
- PowerShell 7.6 or newer, launched in STA mode
- Microsoft Teams PowerShell module 8.1.x
- A Microsoft 365 account assigned the Microsoft Teams Administrator role, with the permissions required for the selected operations

The application checks for the MicrosoftTeams module but does not install or update it automatically. If needed, install version 8.1.0 for the current user with:

```powershell
Install-Module MicrosoftTeams -Scope CurrentUser -RequiredVersion 8.1.0
```

## Run

```powershell
pwsh.exe -STA -NoProfile -File .\Start-TDRUNA.ps1
```

You can also add the following PowerShell 7 launcher to a desktop shortcut:

```text
pwsh.exe -STA -NoProfile -File "C:\Path\To\Start-TDRUNA.ps1"
```

## Project structure

```text
Start-TDRUNA.ps1       Application entry point and UI behavior
src/Views/MainWindow.xaml
                       WPF presentation and layout
src/Services/TeamsService.ps1
                       Microsoft Teams PowerShell module adapter
```

## Features

- Interactive sign-in and disconnect through the Teams PowerShell module
- On-demand user search by full or partial UPN
- Search results limited to 100 eligible users
- User details including current number and voice policies
- Assign or remove a Direct Routing phone number
- Assign a voice routing policy, calling policy, or tenant dial plan
- Refresh selected-user details after changes
- CSV export of current search results
- Separate full CSV export of Enterprise Voice-enabled users
- Scrollable, session-only activity log with timestamps and concise errors
- Light and dark themes
- Busy indicators and temporary action-button states for assignments and full export

## User search and exports

Users are not loaded automatically. Enter a full or partial UPN to search. Each query returns at most 100 active, non-deleted standard accounts with both Teams and Phone System features. Resource accounts, guests, disabled, soft-deleted, and ineligible accounts are excluded. Enterprise Voice does not have to be enabled yet, so licensed users who are not yet voice-enabled remain discoverable.

**Export search results** writes the currently displayed search results to CSV (up to 100 users). **Export all voice-enabled users** is a separate operation that exports users returned by `Get-CsOnlineUser` with `EnterpriseVoiceEnabled` set to true. This export is not limited by the search cap. The tool does not split it into smaller batches, so it may take a long time and can fail if the Teams PowerShell command or session times out, especially in large tenants. If that happens, search for smaller UPN groups and export those results instead.

Phone numbers must use `tel:+` E.164 format, optionally with `;ext=<extension>`. Teams validates whether the number can be assigned. If Teams rejects an assignment, the app displays the error and records a concise version in the activity log.

The activity log is kept in memory for the current session, holds up to 500 entries, and can be cleared from the UI. It is not written to a log file.

## Authentication

The app supports only the Teams PowerShell module's default interactive sign-in experience. The administrator signs in with their Microsoft 365 account and completes any required MFA or Conditional Access prompts. Device-code authentication (for example, `Connect-MicrosoftTeams -UseDeviceAuthentication`) is not supported. Other authentication methods, including certificate- or app-based sign-in, are not currently supported, and none are planned. The app does not collect or persist credentials.

## Copyright and disclaimer

Copyright © 2026 Erik Kleefeldt.

Use this software at your own risk. It is provided "as is", without warranties of any kind. The author is not liable for damages arising from its use.
