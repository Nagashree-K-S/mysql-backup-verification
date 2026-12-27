# Fast tests of the rules, without MySQL. Needs Pester 5.
BeforeAll {
    $script:project = Split-Path (Split-Path $PSScriptRoot)
    Import-Module (Join-Path $project 'src/BackupTools/BackupTools.psd1') -Force

    function script:New-TestConfig([string]$Name) {
        $root = Join-Path $TestDrive $Name
        foreach ($folder in 'full', 'binlog', 'log', 'work') { $null = New-Item -ItemType Directory -Force -Path (Join-Path $root $folder) }
        return [pscustomobject]@{ BackupRoot = $root; SecondCopy = ''; AlertWebhook = ''; KeepVerified = 1; MaxBackupAgeHours = 26; MaxLogAgeMinutes = 60; MinFreeGB = 0; SourceConnection = 'none' }
    }
    function script:Add-TestBackup($Config, [string]$Id, [string]$Log, $Passed = $true) {
        $folder = Join-Path $Config.BackupRoot "full/$Id"
        $null = New-Item -ItemType Directory -Force -Path $folder
        Set-Content -LiteralPath (Join-Path $folder 'data.txt') $Id
        $time = [DateTime]::ParseExact($Id, 'yyyyMMddTHHmmssZ', [cultureinfo]::InvariantCulture).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $hash = (Get-FileHash -LiteralPath (Join-Path $folder 'data.txt')).Hash
        @{ format = 2; id = $Id; startedUtc = $time; finishedUtc = $time; backupBytes = 1; seconds = 1; variables = @{ server_uuid = 'u'; version = '8.0.40' }; startLog = @{ file = $Log; position = 4 }
            files = @(@{ path = 'data.txt'; bytes = 1; sha256 = $hash }); tables = @(); warnings = @() } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $folder 'manifest.json')
        if ($null -ne $Passed) { @{ passed = $Passed; problems = @(); restoreSeconds = 1 } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $folder 'verification.json') }
    }
    function script:Add-TestLog($Config, [string]$Archive, [int[]]$Numbers, [string]$ArchiveId = 'a', [string]$Text = 'x') {
        $folder = Join-Path $Config.BackupRoot "binlog/$Archive"
        $null = New-Item -ItemType Directory -Force -Path $folder
        foreach ($number in $Numbers) { Set-Content -LiteralPath (Join-Path $folder "binlog.$($number.ToString('000000'))") $Text }
        @{ archiveId = $ArchiveId; copiedThroughUtc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); openFile = 'binlog.000099'; openPosition = 4 } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $folder 'state.json')
    }
}

Describe 'Module' {
    It 'exports exactly the functions in Public' {
        $files = (Get-ChildItem (Join-Path $project 'src/BackupTools/Public') -Filter *.ps1).BaseName | Sort-Object
        (Get-Command -Module BackupTools).Name | Sort-Object | Should -Be $files
    }
    It 'documents every exported function' {
        foreach ($command in Get-Command -Module BackupTools) { (Get-Help $command.Name).Synopsis | Should -Not -Match "^\s*$($command.Name)" -Because $command.Name }
    }
    It 'has a changelog entry for its version' {
        $version = (Get-Module BackupTools).Version
        Get-Content -Raw (Join-Path $project 'CHANGELOG.md') | Should -Match "(?m)^## \[$([regex]::Escape("$version"))\]"
    }
}

Describe 'Settings' {
    BeforeEach {
        $root = Join-Path $TestDrive 'settings'
        $null = New-Item -ItemType Directory -Force -Path $root
        $file = Join-Path $TestDrive 'config.psd1'
        function Set-Config([string]$More) { Set-Content -LiteralPath $file "@{ SourceConnection = 'x.cnf'; BackupRoot = '$root'; MySqlBin = '$TestDrive'; ShellBin = '$TestDrive'; $More }" }
    }
    It 'accepts the smallest file and fills in the rest' {
        Set-Config ''
        $config = Import-BackupConfig $file
        $config.KeepVerified | Should -Be 7
        Join-Path $root 'full' | Should -Exist
    }
    It 'accepts the example file apart from its paths' {
        $text = (Get-Content -Raw (Join-Path $project 'config.example.psd1')) -replace "(?m)^(\s+(SourceConnection|BackupRoot|MySqlBin|ShellBin)\s+=).*$", "`$1 '$root'"
        Set-Content -LiteralPath $file $text
        { Import-BackupConfig $file } | Should -Not -Throw
    }
    It 'refuses <Setting>' -ForEach @(
        @{ Setting = 'Thread = 4'; Message = "*Unknown setting 'Thread'*" }
        @{ Setting = 'KeepVerified = 0'; Message = 'KeepVerified must be a number*' }
        @{ Setting = "MinFreeGB = '5'"; Message = 'MinFreeGB must be a number*' }
        @{ Setting = "AlertWebhook = 'http://example.com/x'"; Message = '*https address*' }
        @{ Setting = "Assertions = @(@{ Name = 'x' })"; Message = 'Each assertion needs*' }
        @{ Setting = "SecondCopy = 'settings\copy'"; Message = '*outside BackupRoot*' }
    ) {
        Set-Config $Setting
        { Import-BackupConfig $file } | Should -Throw $Message
    }
}

Describe 'Times and names' {
    It 'reads <Text> as UTC' -ForEach @(@{ Text = '2026-12-23 18:30:00' }, @{ Text = '2026-12-23T18:30:00Z' }) {
        InModuleScope BackupTools -Parameters @{ Text = $Text } { param($Text)
            $time = ConvertFrom-UtcText $Text
            $time.Kind | Should -Be 'Utc'
            $time.Hour | Should -Be 18
        }
    }
    It 'refuses an unclear time' { InModuleScope BackupTools { { ConvertFrom-UtcText '23/12/2026' } | Should -Throw '*is not a UTC time*' } }
    It 'quotes names and undoes the escapes of mysql --batch' {
        InModuleScope BackupTools {
            Format-Name 'a`b' | Should -BeExactly '`a``b`'
            ConvertFrom-BatchText 'a\\nb\tc\\\\d' | Should -BeExactly "a\nb`tc\\d"
        }
    }
}

Describe 'Binary logs' {
    BeforeAll { $config = New-TestConfig 'logs'; Add-TestLog $config 'u' 1, 2, 3, 5 }
    It 'returns the logs in order' {
        InModuleScope BackupTools -Parameters @{ Folder = Join-Path $config.BackupRoot 'binlog/u' } { param($Folder)
            (Get-LogChain $Folder 'binlog.000001' 'binlog.000003').Files | Should -Be 'binlog.000001', 'binlog.000002', 'binlog.000003'
        }
    }
    It 'stops at a missing log and says how far it gets' {
        InModuleScope BackupTools -Parameters @{ Folder = Join-Path $config.BackupRoot 'binlog/u' } { param($Folder)
            { Get-LogChain $Folder 'binlog.000001' } | Should -Throw '*000004 is missing*binlog.000003:*'
        }
    }
    It 'gives a backup the logs that continue it' {
        $config = New-TestConfig 'archives'
        foreach ($name in 'u-reset-20260110T000000Z', 'u-reset-20260120T000000Z', 'u') { Add-TestLog $config $name 1 }
        InModuleScope BackupTools -Parameters @{ Config = $config } { param($Config)
            function Get-Leaf($Time) { Split-Path (Get-ArchiveFolder $Config ([pscustomobject]@{ finishedUtc = $Time; variables = [pscustomobject]@{ server_uuid = 'u' } })) -Leaf }
            Get-Leaf '2026-01-05T00:00:00Z' | Should -Be 'u-reset-20260110T000000Z'
            Get-Leaf '2026-01-15T00:00:00Z' | Should -Be 'u-reset-20260120T000000Z'
            Get-Leaf '2026-01-25T00:00:00Z' | Should -Be 'u'
        }
    }
}

Describe 'Comparison' {
    It 'finds missing tables, other rows, other contents and other objects' {
        InModuleScope BackupTools {
            function New-Table($Name, $Rows, $Sum) { [pscustomobject]@{ name = $Name; rows = $Rows; checksum = $Sum } }
            $want = [pscustomobject]@{ format = 2; tables = @((New-Table 'a' 1 '1'), (New-Table 'b' 1 '1'), (New-Table 'c' 1 '1')); objects = @('view v 1') }
            $have = [pscustomobject]@{ tables = @((New-Table 'a' 2 '1'), (New-Table 'b' 1 '2'), (New-Table 'd' 1 '1')); objects = @('view v 2') }
            $found = (Compare-Fingerprint $want $have) -join '|'
            foreach ($text in 'a has 2 rows', 'b has different contents', 'c is missing', 'd was not in the source', 'Missing or different: view v 1', 'Unexpected: view v 2') { $found | Should -BeLike "*$text*" }
            @(Compare-Fingerprint $want $want).Count | Should -Be 0
        }
    }
}

Describe 'Retention' {
    It 'deletes nothing without enough verified backups' {
        $config = New-TestConfig 'keep'
        $config.KeepVerified = 2
        Add-TestBackup $config '20260101T000000Z' 'binlog.000001'; Add-TestBackup $config '20260102T000000Z' 'binlog.000002' $false
        Remove-OldBackup $config 6>$null
        @(Get-BackupList $config).Count | Should -Be 2
    }
    It 'keeps the newest verified backup, everything after it, and their logs' {
        $config = New-TestConfig 'prune'
        Add-TestLog $config 'u' 1, 2, 3, 4
        Add-TestBackup $config '20260101T000000Z' 'binlog.000001'; Add-TestBackup $config '20260102T000000Z' 'binlog.000003'; Add-TestBackup $config '20260103T000000Z' 'binlog.000004' $false
        Set-Content (Join-Path $config.BackupRoot 'log/2001-01.log') 'old'
        Remove-OldBackup $config 6>$null
        (Get-BackupList $config).Id | Should -Be '20260102T000000Z', '20260103T000000Z'
        (Get-ChildItem (Join-Path $config.BackupRoot 'binlog/u') -Filter 'binlog.*').Name | Should -Be 'binlog.000003', 'binlog.000004'
        Join-Path $config.BackupRoot 'log/2001-01.log' | Should -Not -Exist
    }
}

Describe 'Second copy' {
    BeforeEach {
        $config = New-TestConfig "first-$([guid]::NewGuid())"
        $config.SecondCopy = "$($config.BackupRoot)-second"
        Add-TestLog $config 'u' 1, 2
        Add-TestBackup $config '20260101T000000Z' 'binlog.000001'
    }
    It 'copies only verified backups' {
        Add-TestBackup $config '20260102T000000Z' 'binlog.000002' $false
        Sync-SecondCopy $config 6>$null
        (Get-ChildItem (Join-Path $config.SecondCopy 'full')).Name | Should -Be '20260101T000000Z'
        (Get-ChildItem (Join-Path $config.SecondCopy 'binlog/u') -Filter 'binlog.*').Count | Should -Be 2
    }
    It 'refuses a damaged backup and leaves nothing behind' {
        Set-Content (Join-Path $config.BackupRoot 'full/20260101T000000Z/data.txt') 'changed'
        { Sync-SecondCopy $config 6>$null } | Should -Throw '*is damaged*'
        Get-ChildItem (Join-Path $config.SecondCopy 'full') | Should -BeNullOrEmpty
    }
    It 'keeps its backups when the first folder is emptied' {
        Sync-SecondCopy $config 6>$null
        Get-ChildItem $config.BackupRoot -Recurse -File | Remove-Item -Force
        Sync-SecondCopy $config 6>$null
        Join-Path $config.SecondCopy 'full/20260101T000000Z/manifest.json' | Should -Exist
        Join-Path $config.SecondCopy 'binlog/u/binlog.000001' | Should -Exist
    }
    It 'renames the old logs when the source restarted, instead of mixing them' {
        Sync-SecondCopy $config 6>$null
        Rename-Item (Join-Path $config.BackupRoot 'binlog/u') 'u-reset-20260105T000000Z'
        Add-TestLog $config 'u' 1 'b' 'new'
        Sync-SecondCopy $config -LogsOnly
        Get-Content (Join-Path $config.SecondCopy 'binlog/u/binlog.000001') | Should -Be 'new'
        Get-Content (Join-Path $config.SecondCopy 'binlog/u-reset-20260105T000000Z/binlog.000001') | Should -Be 'x'
    }
    It 'copies logs that an older version set aside without an id' {
        Rename-Item (Join-Path $config.BackupRoot 'binlog/u') 'u-reset-20260105T000000Z'
        Set-Content (Join-Path $config.BackupRoot 'binlog/u-reset-20260105T000000Z/state.json') '{"copiedThroughUtc": "2026-01-04T00:00:00Z", "openFile": "binlog.000003", "openPosition": 4}'
        Add-TestLog $config 'u' 1 'b' 'new'
        Sync-SecondCopy $config 6>$null; Sync-SecondCopy $config 6>$null
        Get-Content (Join-Path $config.SecondCopy 'binlog/u-reset-20260105T000000Z/binlog.000001') | Should -Be 'x'
        (Get-Content -Raw (Join-Path $config.SecondCopy 'binlog/u-reset-20260105T000000Z/state.json') | ConvertFrom-Json).copiedThroughUtc | Should -Not -BeNullOrEmpty
    }
    It 'never copies a backup without its own logs' {
        Set-Content (Join-Path $config.BackupRoot 'binlog/u/state.json') '{"copiedThroughUtc": "2026-01-04T00:00:00Z", "openFile": "binlog.000003", "openPosition": 4}'
        { Sync-SecondCopy $config 6>$null } | Should -Throw '*lacks the binary logs*'
        Get-ChildItem (Join-Path $config.SecondCopy 'full') | Should -BeNullOrEmpty
    }
    It 'refuses a folder that belongs to other logs' {
        Sync-SecondCopy $config 6>$null
        Add-TestLog $config 'u' 1 'other'
        { Sync-SecondCopy $config -LogsOnly } | Should -Throw '*holds other binary logs*'
    }
    It 'is reported when it is missing or unreachable' {
        (Get-BackupStatus $config).Problems -join ';' | Should -BeLike '*cannot be reached*'
        $null = New-Item -ItemType Directory $config.SecondCopy
        (Get-BackupStatus $config).Problems -join ';' | Should -BeLike '*is not in the second copy*'
        Sync-SecondCopy $config 6>$null
        (Get-BackupStatus $config).Problems -join ';' | Should -Not -BeLike '*second copy*'
    }
}

Describe 'Alerts' {
    BeforeEach {
        $config = New-TestConfig "alert-$([guid]::NewGuid())"
        $config.AlertWebhook = 'https://example.invalid/secret'
        Mock -ModuleName BackupTools Invoke-RestMethod { }
    }
    It 'sends a problem once, a new one at once, and the end once' {
        Send-BackupAlert $config -Name 'x' -Problems 'one'; Send-BackupAlert $config -Name 'x' -Problems 'one'
        Should -Invoke -ModuleName BackupTools Invoke-RestMethod -Times 1 -Exactly
        Send-BackupAlert $config -Name 'x' -Problems 'one', 'two'
        Should -Invoke -ModuleName BackupTools Invoke-RestMethod -Times 2 -Exactly
        Send-BackupAlert $config -Name 'x'; Send-BackupAlert $config -Name 'x'
        Should -Invoke -ModuleName BackupTools Invoke-RestMethod -Times 3 -Exactly
    }
    It 'repeats a problem after a day' {
        Send-BackupAlert $config -Name 'x' -Problems 'one'
        Mock -ModuleName BackupTools Get-UtcNow { [DateTime]::UtcNow.AddHours(25) }
        Send-BackupAlert $config -Name 'x' -Problems 'one'
        Should -Invoke -ModuleName BackupTools Invoke-RestMethod -Times 2 -Exactly
    }
    It 'tries again after a failure and never logs the address' {
        Mock -ModuleName BackupTools Invoke-RestMethod { throw 'no route to https://example.invalid/secret' }
        Send-BackupAlert $config -Name 'x' -Problems 'one' 6>$null; Send-BackupAlert $config -Name 'x' -Problems 'one' 6>$null
        Should -Invoke -ModuleName BackupTools Invoke-RestMethod -Times 2 -Exactly
        Get-ChildItem (Join-Path $config.BackupRoot 'log') | Get-Content -Raw | Should -Not -BeLike '*example.invalid*'
    }
    It 'sends nothing without an address' {
        $config.AlertWebhook = ''
        Send-BackupAlert $config -Name 'x' -Problems 'one'
        Should -Invoke -ModuleName BackupTools Invoke-RestMethod -Times 0 -Exactly
    }
}
