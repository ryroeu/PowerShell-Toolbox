BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'AdminToolbox.ps1')
    # No Az modules, sign-in or outbound requests are needed for these fixtures.
    function Get-AzContext { $script:context }
    function Get-AzAccessToken { throw 'Unexpected token request.' }
    function Invoke-AzRestMethod {
        param($Path, $Method, $Payload, $DefaultProfile)
        $script:requests.Add($PSBoundParameters)
        $script:responses.Dequeue()
    }
    $script:context = @{
        Subscription = @{ Id = 'sub-a'; Name = 'Lab' }
        Tenant = @{ Id = 'tenant-a' }
        Account = @{ Id = 'alex@example.org' }
        Environment = @{ Name = 'LabCloud'; ResourceManagerUrl = 'https://arm.example.org/' }
    }
}

Describe 'Azure session and location' {
    BeforeEach {
        Mock Get-Module { $Name -contains 'Az.Accounts' } -ParameterFilter { $ListAvailable -and $Name -like 'Az.*' }
    }

    It 'requires the selected service modules and a signed-in subscription' {
        { Get-AzureScriptContext -Modules Az.Compute } | Should -Throw '*Missing Az.Compute*'
        function Get-AzContext { @{ Account = $script:context.Account; Tenant = $script:context.Tenant } }
        { Get-AzureContext } | Should -Throw '*Set-AzContext*'
    }

    It 'uses the PowerShell location before the environment and CLI defaults without changing subscriptions' {
        $savedDirectory, $savedLocation = $env:AZURE_CONFIG_DIR, $env:AZURE_DEFAULTS_LOCATION
        try {
            $env:AZURE_CONFIG_DIR = $TestDrive
            '[other]', 'location = ignored', '[defaults]', 'location = westeurope' | Set-Content (Join-Path $TestDrive config)
            $env:AZURE_DEFAULTS_LOCATION = 'northeurope'
            $PSDefaultParameterValues = @{ '*:Location' = 'eastus' }
            (Get-AzureContext).DefaultLocation | Should -Be 'eastus'
            $PSDefaultParameterValues = @{}
            (Get-AzureContext).DefaultLocation | Should -Be 'northeurope'
            $env:AZURE_DEFAULTS_LOCATION = $null
            $row = Get-AzureContext
            $row.DefaultLocation | Should -Be 'westeurope'
            $row.SubscriptionId | Should -Be 'sub-a'
            $row.Principal | Should -Be 'alex@example.org'
        }
        finally {
            $env:AZURE_CONFIG_DIR, $env:AZURE_DEFAULTS_LOCATION = $savedDirectory, $savedLocation
        }
    }
}

Describe 'Azure Resource Manager reports' {
    BeforeAll {
        function Get-AzureScriptContext { $script:context }
    }
    BeforeEach {
        $script:requests = [Collections.Generic.List[object]]::new()
        $script:responses = [Collections.Generic.Queue[object]]::new()
    }

    It 'rejects off-cloud, non-HTTPS and user-info links before an ARM request' {
        foreach ($link in 'https://other.example.org/page', 'http://arm.example.org/page', 'https://user@arm.example.org/page') {
            { Invoke-AzureResourceRequest -Context $script:context -Path $link } | Should -Throw '*Unexpected Azure Resource Manager endpoint*'
        }
        $script:requests.Count | Should -Be 0
    }

    It 'follows a same-cloud next link and returns only Function Apps' {
        $script:responses.Enqueue(@{ StatusCode = 200; Content = '{"value":[{"kind":"app,linux"}],"nextLink":"https://arm.example.org/sites?page=2"}' })
        $script:responses.Enqueue(@{ StatusCode = 200; Content = '{
            "value":[{"kind":"functionapp,linux","name":"job","id":"/subscriptions/sub-a/resourceGroups/lab/providers/Microsoft.Web/sites/job",
            "properties":{"siteConfig":{"linuxFxVersion":"PowerShell|7.4"},"serverFarmId":"plan","httpsOnly":true}}]}' })
        $apps = @(Get-AzureFunctionApp -ResourceGroup lab)
        $script:requests[0].Path | Should -BeLike '/subscriptions/sub-a/resourceGroups/lab/providers/Microsoft.Web/sites?api-version=*'
        $script:requests[1].Path | Should -Be '/sites?page=2'
        $script:requests[1].DefaultProfile.Subscription.Id | Should -Be 'sub-a'
        $apps.Count | Should -Be 1
        $apps[0].Runtime | Should -Be 'PowerShell|7.4'
        $apps[0].Plan | Should -Be 'plan'
        $apps[0].ResourceGroup | Should -Be 'lab'
    }

    It 'reads function metadata with fallback fields and preserves an explicit false disabled state' {
        $script:responses.Enqueue(@{ StatusCode = 200; Content = '{
            "value":[{"name":"job/hello","properties":{"config":{"language":"PowerShell","bindings":[{},{}],"disabled":true},
            "isDisabled":false,"invokeUrlTemplate":"https://job.example.org/api/hello"}}]}' })
        $row = Get-AzureFunction -App job -ResourceGroup lab
        $script:requests.Count | Should -Be 1
        $script:requests[0].Method | Should -Be 'GET'
        $script:requests[0].Path | Should -BeLike '*/sites/job/functions?api-version=*'
        $row.Language | Should -Be 'PowerShell'
        $row.Disabled | Should -BeFalse
        $row.Bindings | Should -Be 2
        $row.InvokeURL | Should -Be 'https://job.example.org/api/hello'
    }

    It 'stops before authentication if the site or Kudu hostname does not match' {
        $script:responses.Enqueue(@{ StatusCode = 200; Content = '{"kind":"app"}' })
        $script:responses.Enqueue(@{ StatusCode = 200; Content = '{
            "kind":"functionapp","properties":{"defaultHostName":"job.example.org",
            "hostNameSslStates":[{"hostType":"Repository","name":"other.scm.example.org"}]}}' })
        { Watch-AzureFunctionAppLog -App job -ResourceGroup lab } | Should -Throw '*not a Function App*'
        { Watch-AzureFunctionAppLog -App job -ResourceGroup lab -Provider kudu/trace } | Should -Throw '*matching Kudu hostname*'
        { Watch-AzureFunctionAppLog -App job -ResourceGroup lab -Provider '../logs' } | Should -Throw
        $script:requests.Count | Should -Be 2
    }

    It 'maps daily costs by column name on each page and repeats the original POST body' {
        $script:responses.Enqueue(@{ StatusCode = 200; Content = '{"properties":{
            "columns":[{"name":"Currency"},{"name":"PreTaxCost"},{"name":"UsageDate"}],"rows":[["EUR",1.25,20261201]],"nextLink":"/costs?page=2"}}' })
        $script:responses.Enqueue(@{ StatusCode = 200; Content = '{"properties":{
            "columns":[{"name":"PreTaxCost"},{"name":"UsageDate"},{"name":"Currency"}],"rows":[[2.5,20261202,"EUR"]]}}' })
        $rows = @(Get-AzureDailyCost -Days 2)
        $script:requests.Method | Should -Be 'POST', 'POST'
        $script:requests[1].Payload | Should -Be $script:requests[0].Payload
        $query = $script:requests[0].Payload | ConvertFrom-Json
        $query.dataset.granularity | Should -Be 'Daily'
        ([datetime]$query.timePeriod.to - [datetime]$query.timePeriod.from).TotalSeconds | Should -Be 172799
        $rows.Date | Should -Be '2026-12-01', '2026-12-02'
        $rows.Amount | Should -Be 1.25, 2.5
        $rows[1].Currency | Should -Be 'EUR'
    }

    It 'groups month-to-date costs by service and sorts the largest amount first' {
        $script:responses.Enqueue(@{ StatusCode = 200; Content = '{"properties":{
            "columns":[{"name":"Currency"},{"name":"ServiceName"},{"name":"PreTaxCost"}],"rows":[["EUR","Storage",2],["EUR","Compute",10]]}}' })
        $rows = @(Get-AzureMonthToDateCost)
        ($script:requests[0].Payload | ConvertFrom-Json).dataset.grouping[0].name | Should -Be 'ServiceName'
        $rows.Service | Should -Be 'Compute', 'Storage'
        $rows[0].Amount | Should -Be 10
        $rows[0].PeriodStart | Should -Match '^\d{4}-\d{2}-01$'
    }

    It 'distinguishes no cost data from missing columns and HTTP errors' {
        $script:responses.Enqueue(@{ StatusCode = 204 })
        $script:responses.Enqueue(@{ StatusCode = 200; Content = '{"properties":{"columns":[{"name":"UsageDate"},{"name":"PreTaxCost"}]}}' })
        $script:responses.Enqueue(@{ StatusCode = 403; Content = '{"error":{"message":"Access denied"}}' })
        @(Get-AzureDailyCost).Count | Should -Be 0
        { Get-AzureDailyCost } | Should -Throw '*Missing Cost Management column*Currency*'
        { Get-AzureDailyCost } | Should -Throw '*HTTP 403*Access denied*'
    }
}
