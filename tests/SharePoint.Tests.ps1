BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
    # Replace the SDK boundary even when the developer has a working installation.
    function Import-SharePointSdk { throw 'Unexpected SDK load.' }
    function Connect-SharePointSite {
        param($Url, $ClientId, $Tenant, [switch]$Admin)
        Assert-SharePointAddress $Url -Admin:$Admin
        if ($ClientId -ne 'offline' -or $Tenant -ne 'contoso.onmicrosoft.com') { throw 'Unexpected app or tenant.' }
        $script:context
    }
    function New-SharePointTenant { $script:tenantApi }
    function New-TestPage {
        param([object[]]$Rows, [string]$Cursor)
        Add-Member -InputObject $Rows -NotePropertyMembers @{ PagingInfo = $Cursor; NextStartIndexFromSharePoint = $Cursor }
        return ,$Rows
    }
    $siteUrl = 'https://contoso.sharepoint.com/sites/lab'
    $script:siteArgs = @{ SiteUrl = $siteUrl; ClientId = 'offline'; Tenant = 'contoso.onmicrosoft.com' }
    $script:adminArgs = @{ AdminUrl = 'https://contoso-admin.sharepoint.com'; ClientId = 'offline'; Tenant = 'contoso.onmicrosoft.com' }
}

Describe 'SharePoint reports and changes' {
    BeforeEach {
        $script:writes = [Collections.Generic.List[string]]::new()
        $script:context = [pscustomobject]@{
            Web = [pscustomobject]@{ Url = $siteUrl; Webs = @() }
            Site = [pscustomobject]@{ Url = $siteUrl; RecycleBin = [pscustomobject]@{} }
            Disposed = $false
        }
        $script:context | Add-Member ScriptMethod Load {}
        $script:context | Add-Member ScriptMethod ExecuteQuery {}
        $script:context | Add-Member ScriptMethod Dispose { $this.Disposed = $true }
        $script:context.Web | Add-Member ScriptMethod Retrieve { param($Fields) if ('Url' -notin $Fields) { throw 'Missing site URL.' } }
        $script:context.Site | Add-Member ScriptMethod Retrieve { param($Fields) if ('Url' -notin $Fields) { throw 'Missing collection URL.' } }
        $script:tenantApi = [pscustomobject]@{}
    }

    It 'declares only the two Microsoft packages for every SharePoint tool' {
        $libraries = 'Microsoft.SharePointOnline.CSOM', 'Microsoft.Identity.Client'
        $project = [xml](Get-Content -LiteralPath (Join-Path $PSScriptRoot '..' 'scripts' 'SharePointSdk.csproj') -Raw)
        $project.Project.ItemGroup.PackageReference.Include | Should -Be $libraries
        $tools = @($script:ToolboxCatalog | Where-Object Category -EQ 'SharePoint')
        $tools.Count | Should -Be 9
        foreach ($tool in $tools) {
            $tool.Library | Should -Be $libraries
            $tool.Module | Should -BeNullOrEmpty
        }
    }

    It 'rejects non-SharePoint sites and admin URLs with a path' {
        foreach ($url in 'http://contoso.sharepoint.com', 'https://contoso.sharepoint.com.example.org', 'https://user@contoso.sharepoint.com') {
            { Assert-SharePointAddress $url } | Should -Throw '*HTTPS SharePoint*'
        }
        { Assert-SharePointAddress $siteUrl -Admin } | Should -Throw '*administration URL*'
        { Assert-SharePointAddress 'https://contoso-admin.sharepoint.com/sites/lab' -Admin } | Should -Throw '*administration URL*'
    }

    It 'filters site collections before recursion and requests the subsite template' {
        function Get-SharePointSiteRecord {
            param($Context, [switch]$IncludeOneDrive, [switch]$Detailed)
            if (-not $Context -or -not $IncludeOneDrive -or -not $Detailed) { throw 'Missing inventory options.' }
            [pscustomobject]@{ Url = $siteUrl; StorageUsage = 42; LockState = 'ReadOnly' }
            [pscustomobject]@{ Url = "$siteUrl-other"; LockState = 'Unlock' }
        }
        $child = [pscustomobject]@{ Webs = @(); Url = "$siteUrl/sub"; WebTemplate = $null }
        $child | Add-Member ScriptMethod Retrieve { param($Fields) if ('WebTemplate' -in $Fields) { $this.WebTemplate = 'STS' } }
        $script:context.Web.Webs = @($child)
        $rows = @(Get-SharePointSite @adminArgs -IncludeOneDrive -IncludeSubsites -LockState ReadOnly)
        $rows.Type | Should -Be 'Site', 'Subsite'
        $rows[0].StorageMB | Should -Be 42
        $rows[1].Template | Should -Be 'STS'
        $rows[1].LockState | Should -Be 'ReadOnly'
    }

    It 'searches site users case-insensitively and resolves named groups or all groups' {
        $user = [pscustomobject]@{ Title = 'Alex'; Email = 'alex@example.org'; PrincipalType = 'User'; LoginName = 'i|alex'; IsSiteAdmin = $true }
        $groups = @([pscustomobject]@{ Title = 'Owners'; Users = @($user) }, [pscustomobject]@{ Title = 'Visitors'; Users = @() })
        Add-Member -InputObject $groups -MemberType ScriptMethod -Name GetByName -Value { param($Name) $this | Where-Object Title -EQ $Name }
        $script:context.Web | Add-Member -NotePropertyMembers @{ SiteUsers = @($user); SiteGroups = $groups }
        (Get-SharePointUser @siteArgs -Search 'LEX@').IsSiteAdmin | Should -BeTrue
        @(Get-SharePointUser @siteArgs -Search 'unknown').Count | Should -Be 0
        (Get-SharePointGroupMember @siteArgs).Group | Should -Be 'Owners'
        (Get-SharePointGroupMember @siteArgs -GroupName Owners).Name | Should -Be 'Alex'
        @(Get-SharePointGroupMember @siteArgs -GroupName Visitors).Count | Should -Be 0
    }

    Context 'Recycle bin' {
        BeforeEach {
            $first = [pscustomobject]@{ Id = [guid]::NewGuid(); LeafName = 'a.txt'; DirName = 'Docs'; Size = 1.5MB }
            $second = [pscustomobject]@{ Id = [guid]::NewGuid(); LeafName = 'b.txt'; DirName = 'Docs'; Size = 5 }
            $script:pages = @{
                'FirstStageRecycleBin/' = New-TestPage @($first) 'more'
                'FirstStageRecycleBin/more' = New-TestPage @($second)
                'SecondStageRecycleBin/' = New-TestPage @($first)
            }
            $script:context.Site | Add-Member ScriptMethod GetRecycleBinItems {
                param($Cursor, $Limit, $Ascending, $Order, $Stage)
                if ($Limit -lt 1 -or $Ascending -or $Order -ne 'DeletedDate') { throw 'Unexpected page request.' }
                if (-not $script:pages.ContainsKey("$Stage/$Cursor")) { throw 'Unexpected recycle bin cursor.' }
                return ,$script:pages["$Stage/$Cursor"]
            }
            $script:context.Site.RecycleBin | Add-Member ScriptMethod GetById {
                param($Id)
                $target = [pscustomobject]@{ Id = $Id }
                $target | Add-Member ScriptMethod Restore { $script:writes.Add("restore $($this.Id)") }
                $target | Add-Member ScriptMethod DeleteObject { $script:writes.Add("delete $($this.Id)") }
                $target
            }
        }

        It 'follows cursors, scans both stages and suppresses duplicate IDs' {
            $third = [pscustomobject]@{ Id = [guid]::NewGuid(); LeafName = 'c.txt' }
            $script:pages['SecondStageRecycleBin/'] = New-TestPage @($first, $third)
            $rows = @(Get-SharePointDeletedItem @siteArgs)
            $rows.Name | Should -Be 'a.txt', 'b.txt', 'c.txt'
            $rows[0].SizeMB | Should -Be 1.5
            $rows[0].Folder | Should -Be 'Docs'
        }

        It 'requires a single selection mode and validates all IDs before any change' {
            foreach ($command in 'Restore-SharePointItem', 'Clear-SharePointRecycleBin') {
                { & $command @siteArgs } | Should -Throw '*either*'
                { & $command @siteArgs -All -Id $first.Id } | Should -Throw '*either*'
                { & $command @siteArgs -All -Id @() } | Should -Throw '*either*'
                { & $command @siteArgs -Id @($first.Id, [guid]::NewGuid()) } | Should -Throw '*Nothing was changed*'
            }
            $script:writes.Count | Should -Be 0
        }

        It 'prevents a subsite URL from targeting the whole site collection' {
            $script:context.Site.Url = 'https://contoso.sharepoint.com'
            { Clear-SharePointRecycleBin @siteArgs -All } | Should -Throw '*site collection root*'
            { Restore-SharePointItem @siteArgs -All } | Should -Throw '*site collection root*'
            $script:writes.Count | Should -Be 0
        }

        It 'restores a selected ID once and clears each unique ID exactly once' {
            (Restore-SharePointItem @siteArgs -Id @($second.Id, $second.Id)).Result | Should -Be 'Restored'
            @(Clear-SharePointRecycleBin @siteArgs -All).Count | Should -Be 2
            $script:writes | Should -Be "restore $($second.Id)", "delete $($first.Id)", "delete $($second.Id)"
        }

        It 'does nothing with an empty recycle bin' {
            $script:pages['FirstStageRecycleBin/'] = New-TestPage @()
            $script:pages['SecondStageRecycleBin/'] = New-TestPage @()
            @(Clear-SharePointRecycleBin @siteArgs -All).Count | Should -Be 0
            $script:writes.Count | Should -Be 0
        }

        It 'stops on the first failed update and releases the context' {
            $script:context | Add-Member ScriptMethod ExecuteQuery {
                if ($script:writes.Count) { throw 'Access denied.' }
            } -Force
            { Clear-SharePointRecycleBin @siteArgs -All } | Should -Throw '*Access denied*'
            $script:writes | Should -Be "delete $($first.Id)"
            $script:context.Disposed | Should -BeTrue
        }

        It 'aborts before writing on a repeated cursor or unexpected site' {
            $script:pages['FirstStageRecycleBin/more'] = New-TestPage @($second) 'more'
            { Clear-SharePointRecycleBin @siteArgs -All } | Should -Throw '*repeated*'
            $script:context.Web.Url = "$siteUrl-other"
            { Restore-SharePointItem @siteArgs -All } | Should -Throw '*resolved to*'
            $script:writes.Count | Should -Be 0
            $script:context.Disposed | Should -BeTrue
        }
    }

    Context 'Deleted sites' {
        BeforeEach {
            $deleted = [pscustomobject]@{ Url = $siteUrl; SiteId = [guid]::NewGuid(); StorageMaximumLevel = 8192; DaysRemaining = 20 }
            $other = [pscustomobject]@{ Url = "$siteUrl-other"; SiteId = [guid]::NewGuid() }
            $script:pages = @{ '' = New-TestPage @($deleted) 'next'; next = New-TestPage @($other) }
            $script:tenantApi | Add-Member ScriptMethod GetDeletedSitePropertiesFromSharePoint {
                param($Cursor)
                if ($Cursor -is [NullString]) { return ,$script:pages[''] }
                if (-not $Cursor) { throw 'SharePoint rejects an empty string as the starting index.' }
                return ,$script:pages[$Cursor]
            }
            $script:tenantApi | Add-Member ScriptMethod RemoveDeletedSitePreferId {
                param($Url, $Id)
                $script:writes.Add("$Url $Id")
                [pscustomobject]@{ IsComplete = $true; HasTimedout = $false }
            }
        }

        It 'sends a null string on the first request even when there are no deleted sites' {
            $script:pages[''] = New-TestPage @()
            @(Get-DeletedSharePointSite @adminArgs).Count | Should -Be 0
            $script:writes.Count | Should -Be 0
        }

        It 'reads every page and removes only the requested URL by its site ID' {
            $rows = @(Get-DeletedSharePointSite @adminArgs)
            $rows.Count | Should -Be 2
            $rows[0].StorageQuotaMB | Should -Be 8192
            (Remove-DeletedSharePointSite @adminArgs -SiteUrl @("$siteUrl/", $siteUrl)).Url | Should -Be $siteUrl
            $script:writes | Should -Be "$siteUrl $($deleted.SiteId)"
        }

        It 'rejects unknown and ambiguous URLs, missing IDs and incomplete inventories before writing' {
            { Remove-DeletedSharePointSite @adminArgs -SiteUrl @() -All } | Should -Throw '*either*'
            { Remove-DeletedSharePointSite @adminArgs -SiteUrl @($siteUrl, "$siteUrl-missing") } | Should -Throw '*missing*'
            $other.SiteId = [guid]::Empty
            { Remove-DeletedSharePointSite @adminArgs -All } | Should -Throw '*missing its ID*'
            $other.Url = $siteUrl
            { Remove-DeletedSharePointSite @adminArgs -SiteUrl $siteUrl } | Should -Throw '*multiple sites*'
            $script:pages.next = New-TestPage @($other) 'next'
            { Remove-DeletedSharePointSite @adminArgs -All } | Should -Throw '*repeated*'
            $script:writes.Count | Should -Be 0
        }
    }

    Context 'Site lock' {
        BeforeEach {
            $script:state = [pscustomobject]@{ Url = $siteUrl; LockState = 'Unlock' }
            $script:state | Add-Member ScriptMethod Update {
                $script:writes.Add($this.LockState)
                [pscustomobject]@{ IsComplete = $true; HasTimedout = $false }
            }
            $script:tenantApi | Add-Member ScriptMethod GetSitePropertiesByUrl {
                param($Url, $Detailed)
                if ($Url -ne $siteUrl -or -not $Detailed) { throw 'Unexpected site lookup.' }
                if ($script:writes.Count) { return $script:readback }
                $script:state
            }
        }

        It 'skips unchanged sites and verifies the returned lock after an update' {
            (Set-SharePointSiteLock @adminArgs -SiteUrl $siteUrl -LockState Unlock).LockState | Should -Be 'Unlock'
            $script:readback = [pscustomobject]@{ Url = $siteUrl; LockState = 'ReadOnly'; Title = 'Confirmed' }
            (Set-SharePointSiteLock @adminArgs -SiteUrl $siteUrl -LockState ReadOnly).Title | Should -Be 'Confirmed'
            $script:writes | Should -Be 'ReadOnly'
        }

        It 'rejects a stale readback and disposes the context' {
            $script:readback = [pscustomobject]@{ Url = $siteUrl; LockState = 'Unlock' }
            { Set-SharePointSiteLock @adminArgs -SiteUrl $siteUrl -LockState NoAccess } | Should -Throw '*not confirmed*'
            $script:context.Disposed | Should -BeTrue
        }

        It 'makes no lock change if a different site resolves' {
            $script:state.Url = "$siteUrl-other"
            { Set-SharePointSiteLock @adminArgs -SiteUrl $siteUrl -LockState NoAccess } | Should -Throw '*different site*'
            $script:writes.Count | Should -Be 0
        }

        It 'waits for operation completion and treats server timeouts as errors' {
            Mock Start-Sleep {}
            $operation = [pscustomobject]@{ IsComplete = $false; HasTimedout = $false; PollingInterval = 700 }
            $operation | Add-Member ScriptMethod RefreshLoad { $this.IsComplete = $true }
            Wait-SharePointOperation $script:context $operation
            Should -Invoke Start-Sleep -Exactly -Times 1 -ParameterFilter { $Milliseconds -eq 700 }
            $operation.HasTimedout = $true
            { Wait-SharePointOperation $script:context $operation } | Should -Throw '*timed out*'
        }
    }
}
