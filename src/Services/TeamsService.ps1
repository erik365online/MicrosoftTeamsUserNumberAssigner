Set-StrictMode -Version 3.0

function Test-TdrunaTeamsModule {
    $module = Get-Module -ListAvailable MicrosoftTeams |
        Sort-Object Version -Descending |
        Select-Object -First 1

    [PSCustomObject]@{
        IsAvailable = $null -ne $module
        Version = if ($module) { [string]$module.Version } else { $null }
        Path = if ($module) { $module.Path } else { $null }
    }
}

function Import-TdrunaTeamsModule {
    $module = Get-Module -ListAvailable MicrosoftTeams |
        Sort-Object Version -Descending |
        Select-Object -First 1

    if (-not $module) {
        throw 'The MicrosoftTeams PowerShell module is not installed. Install it for the current user with: Install-Module MicrosoftTeams -Scope CurrentUser'
    }

    Import-Module $module.Path -ErrorAction Stop
}

function Connect-TdrunaTeams {
    [CmdletBinding()] param()

    Import-TdrunaTeamsModule

    try {
        Connect-MicrosoftTeams -ErrorAction Stop
    }
    catch {
        throw "Microsoft Teams connection failed: $($_.Exception.Message)"
    }
}

function Disconnect-TdrunaTeams {
    [CmdletBinding()] param()

    try {
        Disconnect-MicrosoftTeams -ErrorAction Stop
    }
    catch {
        throw "Microsoft Teams disconnection failed: $($_.Exception.Message)"
    }
}

function Get-TdrunaUsers {
    [CmdletBinding()] param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string] $SearchTerm,
        [ValidateRange(1, 100)][int] $MaximumResults = 100
    )

    $SearchTerm = $SearchTerm.Trim()
    if (-not $SearchTerm) { return @() }

    $escapedTerm = $SearchTerm.Replace('`', '``')
    foreach ($wildcard in @('*', '?', '[', ']')) {
        $escapedTerm = $escapedTerm.Replace($wildcard, ('`' + $wildcard))
    }
    $escapedTerm = $escapedTerm.Replace("'", "''")
    $filter = "UserPrincipalName -like '*$escapedTerm*' -and AccountType -eq 'User' -and AccountEnabled -eq `$True -and SoftDeletionTimestamp -eq `$null -and FeatureTypes -Contains 'Teams' -and FeatureTypes -Contains 'PhoneSystem'"

    Get-CsOnlineUser -Filter $filter -ResultSize $MaximumResults -ErrorAction Stop |
        Where-Object {
            $_.UserPrincipalName -and
            $_.AccountType -eq 'User' -and
            $_.AccountEnabled -eq $true -and
            $_.SoftDeletionTimestamp -eq $null -and
            $_.FeatureTypes -contains 'Teams' -and
            $_.FeatureTypes -contains 'PhoneSystem' -and
            $_.SipAddress -notmatch '^sip:[*]|^sip:.*_rpd$'
        } |
        Sort-Object DisplayName, UserPrincipalName |
        Select-Object -First $MaximumResults |
        ForEach-Object {
            [PSCustomObject]@{
                UserPrincipalName = [string]$_.UserPrincipalName
                DisplayName = [string]$_.DisplayName
                SipAddress = [string]$_.SipAddress
                LineUri = [string]$_.LineUri
                OnlineVoiceRoutingPolicy = if ($_.OnlineVoiceRoutingPolicy) { [string]$_.OnlineVoiceRoutingPolicy } else { 'Global' }
                CallingPolicy = if ($_.TeamsCallingPolicy) { [string]$_.TeamsCallingPolicy } else { 'Global' }
                TenantDialPlan = if ($_.TenantDialPlan) { [string]$_.TenantDialPlan } else { 'Global' }
            }
        }
}

function Get-TdrunaAllVoiceUsers {
    [CmdletBinding()] param()

    Get-CsOnlineUser -Filter 'EnterpriseVoiceEnabled -eq $True' -ResultSize 2147483647 -ErrorAction Stop |
        Where-Object {
            $_.UserPrincipalName -and
            $_.EnterpriseVoiceEnabled -eq $true -and
            $_.SipAddress -notmatch '^sip:[*]|^sip:.*_rpd$'
        } |
        Sort-Object DisplayName, UserPrincipalName |
        ForEach-Object {
            [PSCustomObject]@{
                UserPrincipalName = [string]$_.UserPrincipalName
                DisplayName = [string]$_.DisplayName
                SipAddress = [string]$_.SipAddress
                LineUri = [string]$_.LineUri
                EnterpriseVoiceEnabled = [bool]$_.EnterpriseVoiceEnabled
                OnlineVoiceRoutingPolicy = if ($_.OnlineVoiceRoutingPolicy) { [string]$_.OnlineVoiceRoutingPolicy } else { 'Global' }
                CallingPolicy = if ($_.TeamsCallingPolicy) { [string]$_.TeamsCallingPolicy } else { 'Global' }
                TenantDialPlan = if ($_.TenantDialPlan) { [string]$_.TenantDialPlan } else { 'Global' }
            }
        }
}

function Get-TdrunaUser {
    [CmdletBinding()] param([Parameter(Mandatory)][string] $Identity)

    $user = Get-CsOnlineUser -Identity $Identity -ErrorAction Stop

    [PSCustomObject]@{
        UserPrincipalName = [string]$user.UserPrincipalName
        DisplayName = [string]$user.DisplayName
        SipAddress = [string]$user.SipAddress
        LineUri = [string]$user.LineUri
        OnlineVoiceRoutingPolicy = if ($user.OnlineVoiceRoutingPolicy) { [string]$user.OnlineVoiceRoutingPolicy } else { 'Global' }
        CallingPolicy = if ($user.TeamsCallingPolicy) { [string]$user.TeamsCallingPolicy } else { 'Global' }
        TenantDialPlan = if ($user.TenantDialPlan) { [string]$user.TenantDialPlan } else { 'Global' }
    }
}

function Get-TdrunaVoiceRoutingPolicies {
    Get-CsOnlineVoiceRoutingPolicy -ErrorAction Stop |
        Select-Object -ExpandProperty Identity |
        Sort-Object
}

function Get-TdrunaCallingPolicies {
    Get-CsTeamsCallingPolicy -ErrorAction Stop |
        Select-Object -ExpandProperty Identity |
        Sort-Object
}

function Get-TdrunaDialPlans {
    Get-CsTenantDialPlan -ErrorAction Stop |
        Select-Object -ExpandProperty Identity |
        Sort-Object
}

function Set-TdrunaPhoneNumber {
    [CmdletBinding()] param(
        [Parameter(Mandatory)][string] $Identity,
        [Parameter(Mandatory)][string] $PhoneNumber
    )

    if ($PhoneNumber -notmatch '^tel:\+[1-9][0-9]{4,15}(?:;ext=[0-9]+)?$') {
        throw "Invalid LineURI '$PhoneNumber'. Use the format tel:+<country><number>, optionally followed by ;ext=<extension>."
    }

    Set-CsPhoneNumberAssignment -Identity $Identity -PhoneNumber $PhoneNumber -PhoneNumberType DirectRouting -ErrorAction Stop
}

function Remove-TdrunaPhoneNumber {
    [CmdletBinding()] param([Parameter(Mandatory)][string] $Identity)

    Remove-CsPhoneNumberAssignment -Identity $Identity -RemoveAll -ErrorAction Stop
}

function Set-TdrunaVoiceRoutingPolicy {
    [CmdletBinding()] param(
        [Parameter(Mandatory)][string] $Identity,
        [Parameter(Mandatory)][AllowEmptyString()][string] $PolicyName
    )

    Grant-CsOnlineVoiceRoutingPolicy -Identity $Identity -PolicyName $(if ($PolicyName -eq 'Global') { $null } else { $PolicyName }) -ErrorAction Stop
}

function Set-TdrunaCallingPolicy {
    [CmdletBinding()] param(
        [Parameter(Mandatory)][string] $Identity,
        [Parameter(Mandatory)][AllowEmptyString()][string] $PolicyName
    )

    Grant-CsTeamsCallingPolicy -Identity $Identity -PolicyName $(if ($PolicyName -eq 'Global') { $null } else { $PolicyName }) -ErrorAction Stop
}

function Set-TdrunaDialPlan {
    [CmdletBinding()] param(
        [Parameter(Mandatory)][string] $Identity,
        [Parameter(Mandatory)][AllowEmptyString()][string] $PolicyName
    )

    Grant-CsTenantDialPlan -Identity $Identity -PolicyName $(if ($PolicyName -eq 'Global') { $null } else { $PolicyName }) -ErrorAction Stop
}
