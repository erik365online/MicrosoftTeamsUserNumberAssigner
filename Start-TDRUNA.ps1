#Requires -Version 7.0

[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    throw 'This script must run in STA mode. Use: pwsh.exe -STA -NoProfile -File .\Start-TDRUNA.ps1'
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

if (-not ('Tdruna.DwmCaption' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace Tdruna {
    public static class DwmCaption {
        [DllImport("dwmapi.dll", PreserveSig = true)]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int valueSize);

        public static int SetAttribute(IntPtr hwnd, int attribute, int value) {
            return DwmSetWindowAttribute(hwnd, attribute, ref value, sizeof(int));
        }
    }
}
'@
}

$root = $PSScriptRoot
. (Join-Path $root 'src\Services\TeamsService.ps1')

$moduleStatus = Test-TdrunaTeamsModule
if (-not $moduleStatus.IsAvailable) {
    [System.Windows.MessageBox]::Show(
        'The MicrosoftTeams PowerShell module is not installed.`n`nInstall it for the current user:`nInstall-Module MicrosoftTeams -Scope CurrentUser',
        'Prerequisite missing',
        [System.Windows.MessageBoxButton]::OK,
        [System.Windows.MessageBoxImage]::Warning
    )
    return
}

$xamlPath = Join-Path $root 'src\Views\MainWindow.xaml'
if (-not (Test-Path $xamlPath)) {
    throw "XAML file not found: $xamlPath"
}

$xamlReader = [System.Xml.XmlNodeReader]::new([xml](Get-Content -LiteralPath $xamlPath -Raw))
$window = [System.Windows.Markup.XamlReader]::Load($xamlReader)

$controls = @{
    ConnectionIndicator = $window.FindName('ConnectionIndicator')
    ConnectionStatus = $window.FindName('ConnectionStatus')
    ConnectionBadge = $window.FindName('ConnectionBadge')
    ConnectButton = $window.FindName('ConnectButton')
    DisconnectButton = $window.FindName('DisconnectButton')
    SearchBox = $window.FindName('SearchBox')
    SearchHint = $window.FindName('SearchHint')
    UsersEmptyState = $window.FindName('UsersEmptyState')
    UsersEmptyTitle = $window.FindName('UsersEmptyTitle')
    UsersEmptyMessage = $window.FindName('UsersEmptyMessage')
    RefreshButton = $window.FindName('RefreshButton')
    LoadingBar = $window.FindName('LoadingBar')
    UsersGrid = $window.FindName('UsersGrid')
    SelectedName = $window.FindName('SelectedName')
    SelectedUpn = $window.FindName('SelectedUpn')
    SelectedProfile = $window.FindName('SelectedProfile')
    SelectedEmptyState = $window.FindName('SelectedEmptyState')
    AvatarInitials = $window.FindName('AvatarInitials')
    ProfilePhone = $window.FindName('ProfilePhone')
    PhoneNumberBox = $window.FindName('PhoneNumberBox')
    AssignNumberButton = $window.FindName('AssignNumberButton')
    RemoveNumberButton = $window.FindName('RemoveNumberButton')
    VoicePolicyBox = $window.FindName('VoicePolicyBox')
    CallingPolicyBox = $window.FindName('CallingPolicyBox')
    DialPlanBox = $window.FindName('DialPlanBox')
    AssignVoicePolicyButton = $window.FindName('AssignVoicePolicyButton')
    AssignCallingPolicyButton = $window.FindName('AssignCallingPolicyButton')
    AssignDialPlanButton = $window.FindName('AssignDialPlanButton')
    ExportButton = $window.FindName('ExportButton')
    ExportAllVoiceUsersButton = $window.FindName('ExportAllVoiceUsersButton')
    StatusText = $window.FindName('StatusText')
    ActivityLogList = $window.FindName('ActivityLogList')
    ActivityProgress = $window.FindName('ActivityProgress')
    ClearActivityButton = $window.FindName('ClearActivityButton')
    FooterLinks = $window.FindName('FooterLinks')
    ThemeToggle = $window.FindName('ThemeToggle')
}

foreach ($link in $controls.FooterLinks.Inlines | Where-Object { $_ -is [System.Windows.Documents.Hyperlink] }) {
    $link.Add_RequestNavigate({
        param($sender, $eventArgs)

        Start-Process -FilePath $eventArgs.Uri.AbsoluteUri
        $eventArgs.Handled = $true
    })
}

$script:allUsers = @()
$script:selectedUser = $null
$script:connected = $false
$script:isDarkMode = $false
$script:actionState = [PSCustomObject]@{ IsRunning = $false }
$script:activityEntries = [System.Collections.ObjectModel.ObservableCollection[object]]::new()
$controls.ActivityLogList.ItemsSource = $script:activityEntries
$script:searchTimer = [System.Windows.Threading.DispatcherTimer]::new()
$script:searchTimer.Interval = [TimeSpan]::FromMilliseconds(450)

function Set-Status {
    param([string] $Text, [string] $Kind = 'Information')

    $controls.StatusText.Text = $Text
}

function Write-ActivityLog {
    param(
        [Parameter(Mandatory)][string] $Message,
        [ValidateSet('Info', 'Success', 'Warning', 'Error')][string] $Kind = 'Info'
    )

    $cleanMessage = [regex]::Replace($Message, '\s+', ' ').Trim()
    if ($cleanMessage.Length -gt 300) {
        $cleanMessage = $cleanMessage.Substring(0, 297) + '...'
    }

    $entry = [PSCustomObject]@{
        Timestamp = Get-Date -Format 'HH:mm:ss'
        Message = $cleanMessage
        Kind = $Kind
    }

    $script:activityEntries.Add($entry)
    while ($script:activityEntries.Count -gt 500) {
        $script:activityEntries.RemoveAt(0)
    }
    $controls.ActivityLogList.ScrollIntoView($entry)
}

function Get-ShortErrorSummary {
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord] $ErrorRecord)

    $summary = [regex]::Replace($ErrorRecord.Exception.Message, '\s+', ' ').Trim()
    if ($summary.Length -gt 220) {
        $summary = $summary.Substring(0, 217) + '...'
    }

    return $summary
}

function Set-UsersEmptyState {
    param([string] $Title, [string] $Message)

    $controls.UsersEmptyTitle.Text = $Title
    $controls.UsersEmptyMessage.Text = $Message
    $controls.UsersEmptyState.Visibility = [System.Windows.Visibility]::Visible
}

function Clear-SelectedUserView {
    $script:selectedUser = $null
    $controls.SelectedName.Text = 'No user selected'
    $controls.SelectedUpn.Text = ''
    $controls.PhoneNumberBox.Text = ''
    $controls.ProfilePhone.Text = 'Not assigned'
    $controls.AvatarInitials.Text = 'U'
    $controls.SelectedProfile.Visibility = [System.Windows.Visibility]::Collapsed
    $controls.SelectedEmptyState.Visibility = [System.Windows.Visibility]::Visible
    Set-SelectedUserActions -Enabled $false
}

function Set-AppTheme {
    param([bool] $DarkMode)

    $palette = if ($DarkMode) {
        @{
            WindowBrush = '#1B1A1F'; SurfaceBrush = '#25242A'; SurfaceAltBrush = '#2D2C33'; InputBrush = '#201F24'
            TextBrush = '#F2F1F6'; MutedBrush = '#B9B7C2'; BorderBrush = '#403E48'; AccentBrush = '#9293D1'
            AccentDarkBrush = '#C1C1EC'; AccentHoverBrush = '#7778B8'; AccentSoftBrush = '#3B3A58'; ButtonHoverBrush = '#3B3A4B'
            DisabledSurfaceBrush = '#333239'; DisabledTextBrush = '#898791'; SelectedBrush = '#393850'; AlternateRowBrush = '#29282F'
            SuccessBrush = '#6CCB83'; SuccessSoftBrush = '#173421'; DangerBrush = '#FF9999'; DangerSoftBrush = '#4A2528'
        }
    }
    else {
        @{
            WindowBrush = '#F8F9FC'; SurfaceBrush = '#FFFFFF'; SurfaceAltBrush = '#F3F4F8'; InputBrush = '#FFFFFF'
            TextBrush = '#292832'; MutedBrush = '#656473'; BorderBrush = '#E1E2EA'; AccentBrush = '#6264A7'
            AccentDarkBrush = '#464775'; AccentHoverBrush = '#545690'; AccentSoftBrush = '#EFEEF8'; ButtonHoverBrush = '#F1F0F8'
            DisabledSurfaceBrush = '#F1F1F4'; DisabledTextBrush = '#898894'; SelectedBrush = '#EDECF7'; AlternateRowBrush = '#FAFAFC'
            SuccessBrush = '#107C10'; SuccessSoftBrush = '#EAF5EA'; DangerBrush = '#A4262C'; DangerSoftBrush = '#FDF1F1'
        }
    }

    foreach ($resourceName in $palette.Keys) {
        $color = [System.Windows.Media.ColorConverter]::ConvertFromString($palette[$resourceName])
        $window.Resources[$resourceName] = [System.Windows.Media.SolidColorBrush]::new($color)
    }

    if ($script:connected) {
        $controls.ConnectionIndicator.Fill = $window.Resources['SuccessBrush']
        $controls.ConnectionBadge.Background = $window.Resources['SuccessSoftBrush']
        $controls.ConnectionStatus.Foreground = $window.Resources['SuccessBrush']
    }
    else {
        $controls.ConnectionIndicator.Fill = $window.Resources['MutedBrush']
        $controls.ConnectionBadge.Background = $window.Resources['SurfaceAltBrush']
        $controls.ConnectionStatus.Foreground = $window.Resources['MutedBrush']
    }

    $controls.ThemeToggle.Content = if ($DarkMode) { [char]0xE706 } else { [char]0xE708 }
    $controls.ThemeToggle.ToolTip = if ($DarkMode) { 'Switch to light mode' } else { 'Switch to dark mode' }
    [System.Windows.Automation.AutomationProperties]::SetName($controls.ThemeToggle, $controls.ThemeToggle.ToolTip)
    Set-WindowCaptionTheme -DarkMode $DarkMode
}

function Set-WindowCaptionTheme {
    param([bool] $DarkMode)

    $windowHandle = [System.Windows.Interop.WindowInteropHelper]::new($window).Handle
    if ($windowHandle -eq [IntPtr]::Zero) { return }

    $captionColor = if ($DarkMode) { '#25242A' } else { '#FFFFFF' }
    $textColor = if ($DarkMode) { '#F2F1F6' } else { '#292832' }
    $caption = [System.Windows.Media.ColorConverter]::ConvertFromString($captionColor)
    $text = [System.Windows.Media.ColorConverter]::ConvertFromString($textColor)
    $captionRef = [int]($caption.R -bor ($caption.G -shl 8) -bor ($caption.B -shl 16))
    $textRef = [int]($text.R -bor ($text.G -shl 8) -bor ($text.B -shl 16))
    $darkModeValue = [int]$DarkMode

    try {
        [void][Tdruna.DwmCaption]::SetAttribute($windowHandle, 35, $captionRef)
        [void][Tdruna.DwmCaption]::SetAttribute($windowHandle, 36, $textRef)
        [void][Tdruna.DwmCaption]::SetAttribute($windowHandle, 20, $darkModeValue)
    }
    catch {
        # Older Windows versions may not support themed caption attributes.
    }
}

function Set-SelectedUserActions {
    param([bool] $Enabled)

    $actionEnabled = $Enabled -and -not $script:actionState.IsRunning
    $controls.PhoneNumberBox.IsEnabled = $actionEnabled
    $controls.VoicePolicyBox.IsEnabled = $actionEnabled
    $controls.CallingPolicyBox.IsEnabled = $actionEnabled
    $controls.DialPlanBox.IsEnabled = $actionEnabled
    $controls.AssignNumberButton.IsEnabled = $actionEnabled
    $controls.RemoveNumberButton.IsEnabled = $actionEnabled
    $controls.AssignVoicePolicyButton.IsEnabled = $actionEnabled
    $controls.AssignCallingPolicyButton.IsEnabled = $actionEnabled
    $controls.AssignDialPlanButton.IsEnabled = $actionEnabled
}

function Set-ActionAvailability {
    $controls.ConnectButton.IsEnabled = -not $script:connected
    $controls.DisconnectButton.IsEnabled = $script:connected
    $controls.RefreshButton.IsEnabled = $script:connected
    $controls.ExportButton.IsEnabled = $script:allUsers.Count -gt 0
    $controls.ExportAllVoiceUsersButton.IsEnabled = $script:connected
    $controls.SearchBox.IsEnabled = $true
    $controls.UsersGrid.IsEnabled = $true
    Set-SelectedUserActions -Enabled ($null -ne $script:selectedUser)
}

function Invoke-UiOperation {
    param(
        [Parameter(Mandatory)][System.Windows.Controls.Button] $Button,
        [Parameter(Mandatory)][string] $BusyText,
        [Parameter(Mandatory)][string] $RunningStatus,
        [Parameter(Mandatory)][scriptblock] $Operation
    )

    if ($script:actionState.IsRunning) { return }

    $script:actionState.IsRunning = $true
    $originalButtonContent = $Button.Content
    $operationForCallback = $Operation
    $buttonForCallback = $Button
    $controlsForCallback = $controls
    $stateForCallback = $script:actionState

    $Button.Content = $BusyText
    $controls.StatusText.Text = $RunningStatus
    $controls.ActivityProgress.Visibility = [System.Windows.Visibility]::Visible
    $controls.ActivityProgress.IsIndeterminate = $true
    $controls.LoadingBar.IsIndeterminate = $true
    $controls.SearchBox.IsEnabled = $false
    $controls.UsersGrid.IsEnabled = $false
    $controls.PhoneNumberBox.IsEnabled = $false
    $controls.VoicePolicyBox.IsEnabled = $false
    $controls.CallingPolicyBox.IsEnabled = $false
    $controls.DialPlanBox.IsEnabled = $false
    foreach ($actionButton in @(
        $controls.ConnectButton, $controls.DisconnectButton, $controls.RefreshButton,
        $controls.AssignNumberButton, $controls.RemoveNumberButton,
        $controls.AssignVoicePolicyButton, $controls.AssignCallingPolicyButton, $controls.AssignDialPlanButton,
        $controls.ExportButton, $controls.ExportAllVoiceUsersButton
    )) {
        $actionButton.IsEnabled = $false
    }
    Write-ActivityLog -Message $RunningStatus

    $callback = {
        try {
            & $operationForCallback
        }
        finally {
            $buttonForCallback.Content = $originalButtonContent
            $controlsForCallback.ActivityProgress.Visibility = [System.Windows.Visibility]::Collapsed
            $controlsForCallback.LoadingBar.IsIndeterminate = $false
            $stateForCallback.IsRunning = $false
            Set-ActionAvailability
        }
    }.GetNewClosure()

    [void]$window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]$callback)
}

function Confirm-Operation {
    param([string] $Prompt, [string] $Title)

    $result = [System.Windows.MessageBox]::Show(
        $Prompt,
        $Title,
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )

    return $result -eq [System.Windows.MessageBoxResult]::Yes
}

function Search-Users {
    param([string] $SearchTerm)

    $SearchTerm = $SearchTerm.Trim()
    if (-not $SearchTerm) {
        $script:allUsers = @()
        $controls.UsersGrid.ItemsSource = $null
        $controls.ExportButton.IsEnabled = $false
        Set-UsersEmptyState -Title 'Find a Teams user' -Message 'Search by UPN to find active Teams Phone users.'
        Clear-SelectedUserView
        $controls.StatusText.Text = 'Enter a UPN or part of a UPN to search.'
        Write-ActivityLog -Message 'Search cleared.'
        return
    }

    if (-not $script:connected) {
        Set-UsersEmptyState -Title 'Connect to Teams' -Message 'Connect to Teams before searching.'
        $controls.StatusText.Text = 'Connect to Microsoft Teams before searching.'
        return
    }

    $controls.LoadingBar.IsIndeterminate = $true
    Set-UsersEmptyState -Title 'Searching users' -Message 'Searching eligible Teams Phone users...'
    $controls.StatusText.Text = 'Searching Teams users...'
    Write-ActivityLog -Message 'Searching eligible Teams users.'

    try {
        $script:allUsers = @(Get-TdrunaUsers -SearchTerm $SearchTerm -MaximumResults 100)
        $controls.UsersGrid.ItemsSource = $script:allUsers
        $controls.StatusText.Text = "Showing up to 100 matches. $($script:allUsers.Count) returned."
        $controls.ExportButton.IsEnabled = $script:allUsers.Count -gt 0
        Write-ActivityLog -Message "$($script:allUsers.Count) eligible user(s) found." -Kind $(if ($script:allUsers.Count) { 'Success' } else { 'Warning' })
        Clear-SelectedUserView
        if ($script:allUsers.Count -gt 0) {
            $controls.UsersEmptyState.Visibility = [System.Windows.Visibility]::Collapsed
        }
        else {
            Set-UsersEmptyState -Title 'No eligible users found' -Message 'Try another UPN.'
        }
    }
    catch {
        Set-UsersEmptyState -Title 'Search could not be completed' -Message 'Check your Teams connection and try again.'
        Write-ActivityLog -Message "User search failed: $(Get-ShortErrorSummary -ErrorRecord $_)" -Kind 'Error'
        [System.Windows.MessageBox]::Show($_.Exception.Message, 'Load users failed', 'OK', 'Error')
        $controls.StatusText.Text = 'Could not load users'
    }
    finally {
        $controls.LoadingBar.IsIndeterminate = $false
    }
}

function Load-PolicyLists {
    $voicePolicies = @('Global') + @(Get-TdrunaVoiceRoutingPolicies)
    $callingPolicies = @('Global') + @(Get-TdrunaCallingPolicies)
    $dialPlans = @('Global') + @(Get-TdrunaDialPlans)

    $controls.VoicePolicyBox.ItemsSource = $voicePolicies
    $controls.CallingPolicyBox.ItemsSource = $callingPolicies
    $controls.DialPlanBox.ItemsSource = $dialPlans
}

function Select-UserByItem {
    param([object] $Item)

    if ($null -eq $Item) { return }

    try {
        $controls.LoadingBar.IsIndeterminate = $true
        $controls.StatusText.Text = 'Loading selected user...'
        $script:selectedUser = Get-TdrunaUser -Identity $Item.UserPrincipalName

        $controls.SelectedName.Text = if ($script:selectedUser.DisplayName) { $script:selectedUser.DisplayName } else { $script:selectedUser.UserPrincipalName }
        $controls.SelectedUpn.Text = $script:selectedUser.UserPrincipalName
        $controls.PhoneNumberBox.Text = $script:selectedUser.LineUri
        $controls.ProfilePhone.Text = if ($script:selectedUser.LineUri) { $script:selectedUser.LineUri } else { 'Not assigned' }
        $nameParts = @($controls.SelectedName.Text -split '\s+' | Where-Object { $_ })
        $controls.AvatarInitials.Text = if ($nameParts.Count -gt 1) {
            $nameParts[0].Substring(0, 1) + $nameParts[-1].Substring(0, 1)
        }
        else {
            $controls.SelectedName.Text.Substring(0, [Math]::Min(2, $controls.SelectedName.Text.Length))
        }
        $controls.SelectedProfile.Visibility = [System.Windows.Visibility]::Visible
        $controls.SelectedEmptyState.Visibility = [System.Windows.Visibility]::Collapsed

        $controls.VoicePolicyBox.SelectedItem = $script:selectedUser.OnlineVoiceRoutingPolicy
        $controls.CallingPolicyBox.SelectedItem = $script:selectedUser.CallingPolicy
        $controls.DialPlanBox.SelectedItem = $script:selectedUser.TenantDialPlan

        Set-SelectedUserActions -Enabled $true
        $controls.StatusText.Text = 'Selected: ' + $script:selectedUser.UserPrincipalName
        Write-ActivityLog -Message "Selected user: $($script:selectedUser.UserPrincipalName)."
    }
    catch {
        Write-ActivityLog -Message "Could not load selected user: $(Get-ShortErrorSummary -ErrorRecord $_)" -Kind 'Error'
        [System.Windows.MessageBox]::Show($_.Exception.Message, 'Load user failed', 'OK', 'Error')
        $controls.StatusText.Text = 'Could not load selected user'
    }
    finally {
        $controls.LoadingBar.IsIndeterminate = $false
    }
}

function Refresh-SelectedUser {
    if ($script:selectedUser) {
        $identity = $script:selectedUser.UserPrincipalName
        Select-UserByItem -Item ([PSCustomObject]@{ UserPrincipalName = $identity })

        try {
            $script:allUsers = @(Get-TdrunaUsers -SearchTerm $controls.SearchBox.Text -MaximumResults 100)
            $controls.UsersGrid.ItemsSource = $script:allUsers
            $matchingUser = $script:allUsers | Where-Object UserPrincipalName -eq $identity | Select-Object -First 1
            if ($matchingUser) {
                $controls.UsersGrid.SelectedItem = $matchingUser
                $controls.UsersGrid.ScrollIntoView($matchingUser)
            }
        }
        catch {
            $controls.StatusText.Text = 'User updated, but the user list could not be refreshed'
            Write-ActivityLog -Message "User updated, but refresh failed: $(Get-ShortErrorSummary -ErrorRecord $_)" -Kind 'Warning'
        }
    }
}

$controls.ConnectButton.Add_Click({
    if ($script:connected) { return }

    $controls.LoadingBar.IsIndeterminate = $true
    $controls.StatusText.Text = 'Connecting to Microsoft Teams...'
    Write-ActivityLog -Message 'Connecting to Microsoft Teams...'

    try {
        Connect-TdrunaTeams
        $script:connected = $true
        $controls.ConnectionIndicator.Fill = $window.Resources['SuccessBrush']
        $controls.ConnectionBadge.Background = $window.Resources['SuccessSoftBrush']
        $controls.ConnectionStatus.Foreground = $window.Resources['SuccessBrush']
        $controls.ConnectionStatus.Text = 'Connected'
        Write-ActivityLog -Message 'Connected to Microsoft Teams.' -Kind 'Success'
        $controls.ConnectButton.IsEnabled = $false
        $controls.DisconnectButton.IsEnabled = $true
        $controls.DisconnectButton.Visibility = [System.Windows.Visibility]::Visible
        $controls.RefreshButton.IsEnabled = $true
        $controls.ExportAllVoiceUsersButton.IsEnabled = $true

        Load-PolicyLists
        if ($controls.SearchBox.Text.Trim()) {
            Search-Users -SearchTerm $controls.SearchBox.Text
        }
        else {
            Set-UsersEmptyState -Title 'Search for a user' -Message 'Search by UPN to find active Teams Phone users.'
            $controls.StatusText.Text = 'Connected. Enter a UPN to search.'
        }
    }
    catch {
        $script:connected = $false
        Write-ActivityLog -Message "Connection failed: $(Get-ShortErrorSummary -ErrorRecord $_)" -Kind 'Error'
        [System.Windows.MessageBox]::Show($_.Exception.Message, 'Connection failed', 'OK', 'Error')
        $controls.StatusText.Text = 'Connection failed'
    }
    finally {
        $controls.LoadingBar.IsIndeterminate = $false
    }
})

$controls.DisconnectButton.Add_Click({
    if (-not $script:connected) { return }

    try {
        Disconnect-TdrunaTeams
        Write-ActivityLog -Message 'Disconnected from Microsoft Teams.' -Kind 'Warning'
    }
    catch {
        Write-ActivityLog -Message "Disconnect failed: $(Get-ShortErrorSummary -ErrorRecord $_)" -Kind 'Error'
        [System.Windows.MessageBox]::Show($_.Exception.Message, 'Disconnection failed', 'OK', 'Error')
    }

    $script:connected = $false
    $script:allUsers = @()
    $script:selectedUser = $null
    $controls.UsersGrid.ItemsSource = $null
    $controls.ConnectionIndicator.Fill = $window.Resources['MutedBrush']
    $controls.ConnectionBadge.Background = $window.Resources['SurfaceAltBrush']
    $controls.ConnectionStatus.Foreground = $window.Resources['MutedBrush']
    $controls.ConnectionStatus.Text = 'Disconnected'
    $controls.ConnectButton.IsEnabled = $true
    $controls.DisconnectButton.IsEnabled = $false
    $controls.DisconnectButton.Visibility = [System.Windows.Visibility]::Collapsed
    $controls.RefreshButton.IsEnabled = $false
    $controls.ExportButton.IsEnabled = $false
    $controls.ExportAllVoiceUsersButton.IsEnabled = $false
    Set-UsersEmptyState -Title 'Connect to Teams' -Message 'Connect to Microsoft Teams to search for users.'
    Clear-SelectedUserView
    $controls.StatusText.Text = 'Disconnected'
})

$controls.ClearActivityButton.Add_Click({
    $script:activityEntries.Clear()
    Write-ActivityLog -Message 'Activity history cleared.'
})

$controls.ThemeToggle.Add_Checked({ Set-AppTheme -DarkMode $true })
$controls.ThemeToggle.Add_Unchecked({ Set-AppTheme -DarkMode $false })
$window.Add_SourceInitialized({ Set-WindowCaptionTheme -DarkMode $script:isDarkMode })

$script:searchTimer.Add_Tick({
    $script:searchTimer.Stop()
    Search-Users -SearchTerm $controls.SearchBox.Text
})

$controls.RefreshButton.Add_Click({
    Search-Users -SearchTerm $controls.SearchBox.Text
})

$controls.SearchBox.Add_TextChanged({
    $text = $controls.SearchBox.Text.Trim()
    $controls.SearchHint.Visibility = if ($text) { [System.Windows.Visibility]::Collapsed } else { [System.Windows.Visibility]::Visible }
    $script:searchTimer.Stop()

    $script:allUsers = @()
    $controls.UsersGrid.ItemsSource = $null
    $controls.ExportButton.IsEnabled = $false
    Clear-SelectedUserView
    $controls.PhoneNumberBox.Text = ''

    if (-not $text) {
        Set-UsersEmptyState -Title 'Find a Teams user' -Message 'Search by UPN to find active Teams Phone users.'
        $controls.StatusText.Text = 'Enter a UPN or part of a UPN to search.'
        return
    }

    if (-not $script:connected) {
        Set-UsersEmptyState -Title 'Connect to Teams' -Message 'Connect to Teams before searching.'
        $controls.StatusText.Text = 'Connect to Microsoft Teams before searching.'
        return
    }

    Set-UsersEmptyState -Title 'Searching users' -Message 'Searching eligible Teams Phone users...'
    $controls.StatusText.Text = 'Waiting for search input...'
    $script:searchTimer.Start()
})

$controls.UsersGrid.Add_SelectionChanged({
    Select-UserByItem -Item $controls.UsersGrid.SelectedItem
})

$controls.AssignNumberButton.Add_Click({
    if (-not $script:selectedUser) { return }

    $phoneNumber = $controls.PhoneNumberBox.Text.Trim()
    $identity = $script:selectedUser.UserPrincipalName
    if (-not (Confirm-Operation -Prompt "Assign '$phoneNumber' to '$identity'?" -Title 'Confirm number assignment')) { return }

    $operation = {
        try {
            Set-TdrunaPhoneNumber -Identity $script:selectedUser.UserPrincipalName -PhoneNumber $controls.PhoneNumberBox.Text.Trim()
            Write-ActivityLog -Message "Number assigned to $($script:selectedUser.UserPrincipalName)." -Kind 'Success'
            $controls.StatusText.Text = 'Phone number assigned successfully.'
            [System.Windows.MessageBox]::Show('Phone number assigned successfully.', 'Assignment completed', 'OK', 'Information')
            Refresh-SelectedUser
        }
        catch {
            $errorSummary = Get-ShortErrorSummary -ErrorRecord $_
            Write-ActivityLog -Message "Number assignment failed: $errorSummary" -Kind 'Error'
            $controls.StatusText.Text = "Number assignment failed: $errorSummary"
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Number assignment failed', 'OK', 'Error')
        }
    }

    Invoke-UiOperation -Button $controls.AssignNumberButton -BusyText 'Assigning...' -RunningStatus 'Assigning phone number...' -Operation $operation
})

$controls.RemoveNumberButton.Add_Click({
    if (-not $script:selectedUser) { return }

    if (-not (Confirm-Operation -Prompt "Remove the assigned phone number from '$($script:selectedUser.UserPrincipalName)'?" -Title 'Confirm number removal')) { return }

    $operation = {
        try {
            Remove-TdrunaPhoneNumber -Identity $script:selectedUser.UserPrincipalName
            Write-ActivityLog -Message "Phone number removed from $($script:selectedUser.UserPrincipalName)." -Kind 'Success'
            $controls.StatusText.Text = 'Phone number removed successfully.'
            [System.Windows.MessageBox]::Show('Phone number removed successfully.', 'Removal completed', 'OK', 'Information')
            Refresh-SelectedUser
        }
        catch {
            $errorSummary = Get-ShortErrorSummary -ErrorRecord $_
            Write-ActivityLog -Message "Number removal failed: $errorSummary" -Kind 'Error'
            $controls.StatusText.Text = "Number removal failed: $errorSummary"
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Number removal failed', 'OK', 'Error')
        }
    }

    Invoke-UiOperation -Button $controls.RemoveNumberButton -BusyText 'Removing...' -RunningStatus 'Removing phone number...' -Operation $operation
})

$controls.AssignVoicePolicyButton.Add_Click({
    if (-not $script:selectedUser -or -not $controls.VoicePolicyBox.SelectedItem) { return }

    $operation = {
        try {
            Set-TdrunaVoiceRoutingPolicy -Identity $script:selectedUser.UserPrincipalName -PolicyName ([string]$controls.VoicePolicyBox.SelectedItem)
            Write-ActivityLog -Message "Voice routing policy assigned to $($script:selectedUser.UserPrincipalName)." -Kind 'Success'
            $controls.StatusText.Text = 'Voice routing policy assigned successfully.'
            [System.Windows.MessageBox]::Show('Voice routing policy assigned successfully.', 'Assignment completed', 'OK', 'Information')
            Refresh-SelectedUser
        }
        catch {
            $errorSummary = Get-ShortErrorSummary -ErrorRecord $_
            Write-ActivityLog -Message "Voice routing policy assignment failed: $errorSummary" -Kind 'Error'
            $controls.StatusText.Text = "Voice routing policy assignment failed: $errorSummary"
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Policy assignment failed', 'OK', 'Error')
        }
    }

    Invoke-UiOperation -Button $controls.AssignVoicePolicyButton -BusyText 'Assigning...' -RunningStatus 'Assigning voice routing policy...' -Operation $operation
})

$controls.AssignCallingPolicyButton.Add_Click({
    if (-not $script:selectedUser -or -not $controls.CallingPolicyBox.SelectedItem) { return }

    $operation = {
        try {
            Set-TdrunaCallingPolicy -Identity $script:selectedUser.UserPrincipalName -PolicyName ([string]$controls.CallingPolicyBox.SelectedItem)
            Write-ActivityLog -Message "Calling policy assigned to $($script:selectedUser.UserPrincipalName)." -Kind 'Success'
            $controls.StatusText.Text = 'Calling policy assigned successfully.'
            [System.Windows.MessageBox]::Show('Calling policy assigned successfully.', 'Assignment completed', 'OK', 'Information')
            Refresh-SelectedUser
        }
        catch {
            $errorSummary = Get-ShortErrorSummary -ErrorRecord $_
            Write-ActivityLog -Message "Calling policy assignment failed: $errorSummary" -Kind 'Error'
            $controls.StatusText.Text = "Calling policy assignment failed: $errorSummary"
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Policy assignment failed', 'OK', 'Error')
        }
    }

    Invoke-UiOperation -Button $controls.AssignCallingPolicyButton -BusyText 'Assigning...' -RunningStatus 'Assigning calling policy...' -Operation $operation
})

$controls.AssignDialPlanButton.Add_Click({
    if (-not $script:selectedUser -or -not $controls.DialPlanBox.SelectedItem) { return }

    $operation = {
        try {
            Set-TdrunaDialPlan -Identity $script:selectedUser.UserPrincipalName -PolicyName ([string]$controls.DialPlanBox.SelectedItem)
            Write-ActivityLog -Message "Tenant dial plan assigned to $($script:selectedUser.UserPrincipalName)." -Kind 'Success'
            $controls.StatusText.Text = 'Tenant dial plan assigned successfully.'
            [System.Windows.MessageBox]::Show('Tenant dial plan assigned successfully.', 'Assignment completed', 'OK', 'Information')
            Refresh-SelectedUser
        }
        catch {
            $errorSummary = Get-ShortErrorSummary -ErrorRecord $_
            Write-ActivityLog -Message "Tenant dial plan assignment failed: $errorSummary" -Kind 'Error'
            $controls.StatusText.Text = "Tenant dial plan assignment failed: $errorSummary"
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Dial plan assignment failed', 'OK', 'Error')
        }
    }

    Invoke-UiOperation -Button $controls.AssignDialPlanButton -BusyText 'Assigning...' -RunningStatus 'Assigning tenant dial plan...' -Operation $operation
})

$controls.ExportButton.Add_Click({
    if ($script:allUsers.Count -eq 0) { return }

    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'CSV files (*.csv)|*.csv'
    $dialog.FileName = 'TeamsDirectRoutingUsers.csv'

    if ($dialog.ShowDialog() -ne $true) { return }

    $script:exportFilePath = $dialog.FileName
    $operation = {
        try {
            $script:allUsers | Export-Csv -LiteralPath $script:exportFilePath -NoTypeInformation -Encoding utf8
            $controls.StatusText.Text = "$($script:allUsers.Count) search result(s) exported"
            Write-ActivityLog -Message "Exported $($script:allUsers.Count) search result(s) to CSV." -Kind 'Success'
            [System.Windows.MessageBox]::Show("Exported $($script:allUsers.Count) search result(s) to:`n$script:exportFilePath", 'Export completed', 'OK', 'Information')
        }
        catch {
            $errorSummary = Get-ShortErrorSummary -ErrorRecord $_
            $controls.StatusText.Text = "Search result export failed: $errorSummary"
            Write-ActivityLog -Message "Search result export failed: $errorSummary" -Kind 'Error'
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Export failed', 'OK', 'Error')
        }
    }

    Invoke-UiOperation -Button $controls.ExportButton -BusyText 'Exporting...' -RunningStatus 'Exporting current search results...' -Operation $operation
})

$controls.ExportAllVoiceUsersButton.Add_Click({
    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'CSV files (*.csv)|*.csv'
    $dialog.FileName = 'TeamsVoiceEnabledUsers.csv'

    if ($dialog.ShowDialog() -ne $true) { return }

    $script:exportFilePath = $dialog.FileName
    $operation = {
        try {
            $voiceUsers = @(Get-TdrunaAllVoiceUsers)
            $voiceUsers | Export-Csv -LiteralPath $script:exportFilePath -NoTypeInformation -Encoding utf8
            $controls.StatusText.Text = "$($voiceUsers.Count) voice-enabled users exported"
            Write-ActivityLog -Message "Exported $($voiceUsers.Count) voice-enabled user(s) to CSV." -Kind 'Success'
            [System.Windows.MessageBox]::Show("Exported $($voiceUsers.Count) voice-enabled users to:`n$script:exportFilePath", 'Export completed', 'OK', 'Information')
        }
        catch {
            $errorSummary = Get-ShortErrorSummary -ErrorRecord $_
            $controls.StatusText.Text = 'Full voice-user export failed'
            Write-ActivityLog -Message "Voice-enabled user export failed: $errorSummary" -Kind 'Error'
            [System.Windows.MessageBox]::Show($_.Exception.Message, 'Export failed', 'OK', 'Error')
        }
    }

    Invoke-UiOperation -Button $controls.ExportAllVoiceUsersButton -BusyText 'Exporting...' -RunningStatus 'Loading all voice-enabled Teams users...' -Operation $operation
})

$window.Add_Closed({
    if ($script:connected) {
        try { Disconnect-TdrunaTeams } catch { }
    }
})

Write-ActivityLog -Message 'Ready.'
$window.ShowDialog() | Out-Null
