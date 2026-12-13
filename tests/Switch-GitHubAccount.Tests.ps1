#Requires -Version 7.3
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\Switch-GitHubAccount.ps1" -Account test
$script:NativeAccountCommand = ${function:Invoke-AccountCommand}
$script:RealGetCommand = Get-Command Get-Command
$temporary = Join-Path ([IO.Path]::GetTempPath()) ("github-switch-tests-" + [guid]::NewGuid())
$oldGlobal = $env:GIT_CONFIG_GLOBAL
$oldNoSystem = $env:GIT_CONFIG_NOSYSTEM
$environmentNames = @(
    'GH_TOKEN', 'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN',
    'GIT_CONFIG_COUNT', 'GIT_CONFIG_PARAMETERS',
    'GIT_AUTHOR_NAME', 'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL', 'EMAIL'
)
$oldEnvironment = @{}
$script:Passed = 0

function Assert-True {
    param([bool] $Condition, [string] $Message)
    if (-not $Condition) { throw $Message }
}

function Get-Command {
    param([string] $Name, $CommandType, $ErrorAction)
    if ($Name -eq 'gh') {
        return [pscustomobject]@{ Source = $script:FakeGhPath }
    }
    & $script:RealGetCommand -Name $Name -CommandType Application -ErrorAction Stop
}

function Invoke-AccountCommand {
    param([string] $File, [string[]] $Arguments)
    if ($File -eq 'gh') {
        $text = $Arguments -join ' '
        $output = @()
        $code = 0
        if ($text -like 'auth status *') {
            $output = @(@{
                hosts = @{ 'github.com' = @($script:SavedAccounts | ForEach-Object {
                    @{ login = $_; active = ($script:Active -eq $_) }
                }) }
            } | ConvertTo-Json -Depth 5 -Compress)
        }
        elseif ($text -eq 'config get git_protocol --host github.com') {
            $output = @($script:Protocol)
        }
        elseif ($text -like 'auth token *') {
            if ($script:TokenFailure) { $code = 1 }
            $script:Selected = $Arguments[-1]
            $output = @('fake-test-token')
        }
        elseif ($text -like 'api * user *') {
            if ($script:ApiFailure) { $code = 1 }
            $login = if ($script:WrongIdentity) { 'unexpected' } else { $script:Selected }
            $id = switch ($script:Selected) { first { 101 } second { 202 } default { 303 } }
            if ($script:InvalidProfile) { $id = $script:InvalidId }
            $output = @(@{ login = $login; id = $id } | ConvertTo-Json -Compress)
        }
        elseif ($text -like 'api * repos/*') {
            $output = @($script:Permission)
        }
        elseif ($text -like 'auth switch *') {
            $script:Active = $Arguments[-1]
            $script:SwitchCalls++
        }
        else { throw "Unexpected mocked gh call: $text" }
        return [pscustomobject]@{ Code = $code; Output = $output }
    }
    if (($script:FailWrite -or ($script:FailWriteKey -and $Arguments -contains $script:FailWriteKey)) -and
        $Arguments -contains '--add') {
        $script:FailWrite = $false
        $script:FailWriteKey = ''
        return [pscustomobject]@{ Code = 1; Output = @('simulated lock') }
    }
    & $script:NativeAccountCommand -File $File -Arguments $Arguments
}

function Invoke-AccountBrowserLogin {
    param([string] $Protocol)
    $script:LoginCalls++
    $script:LoginProtocol = $Protocol
    $script:LoginConfig = $env:GIT_CONFIG_GLOBAL
    $null = & $script:NativeAccountCommand -File git `
        -Arguments @('config', '--global', 'test.loginSetup', 'isolated')
    if ($script:LoginAccount -notin $script:SavedAccounts) {
        $script:SavedAccounts += $script:LoginAccount
    }
    $script:Active = $script:LoginAccount
    if ($script:LoginFailure) {
        throw 'GitHub login failed or was cancelled.'
    }
}

function Invoke-TestCase {
    param([string] $Name, [scriptblock] $Body)
    & $Body
    $script:Passed++
    Write-Host "PASS: $Name"
}

function Assert-SwitchFails {
    param([string] $Expected, [string] $Account = 'second', [string] $Scope = 'Repository')
    $message = ''
    try {
        Invoke-GitHubAccountSwitch -Account $Account -Scope $Scope `
            -RepositoryPath $script:Repo -Remote origin
    }
    catch { $message = $_.Exception.Message }
    Assert-True ($message -like "*$Expected*") "Expected failure containing '$Expected', got '$message'."
}

try {
    foreach ($name in $environmentNames) {
        $oldEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        if (Test-Path -LiteralPath "Env:\$name") {
            Remove-Item -LiteralPath "Env:\$name"
        }
    }
    $null = New-Item -ItemType Directory -Path $temporary
    $env:GIT_CONFIG_GLOBAL = Join-Path $temporary 'global.gitconfig'
    $env:GIT_CONFIG_NOSYSTEM = '1'
    $script:Repo = Join-Path $temporary 'repo'
    $null = New-Item -ItemType Directory -Path $script:Repo
    $null = & $script:NativeAccountCommand -File git -Arguments @('init', $script:Repo)
    $null = & $script:NativeAccountCommand -File git `
        -Arguments @('-C', $script:Repo, 'remote', 'add', 'origin', 'https://github.com/owner/example.git')
    $script:FakeGhPath = Join-Path $temporary "fake gh's executable"
    [IO.File]::WriteAllText($script:FakeGhPath, "#!/bin/sh`nprintf '%s\n' fake-test-token`n")
    $script:Active = 'first'
    $script:SavedAccounts = @('first', 'second')
    $script:LoginAccount = 'second'
    $script:LoginFailure = $false
    $script:LoginCalls = 0
    $script:LoginProtocol = ''
    $script:LoginConfig = ''
    $script:Protocol = 'https'
    $script:Selected = ''
    $script:SwitchCalls = 0
    $script:TokenFailure = $false
    $script:ApiFailure = $false
    $script:WrongIdentity = $false
    $script:InvalidProfile = $false
    $script:InvalidId = $null
    $script:Permission = 'true'
    $script:FailWrite = $false
    $script:FailWriteKey = ''

    Invoke-TestCase 'Repository pin persists without commits or changing active gh account' {
        Invoke-GitHubAccountSwitch -Account second -Scope Repository -RepositoryPath $script:Repo -Remote origin
        Assert-True ($script:Active -eq 'first' -and $script:SwitchCalls -eq 0) 'Repository mode changed gh globally.'
        $username = & $script:NativeAccountCommand -File git `
            -Arguments @('-C', $script:Repo, 'config', '--local', '--get', 'credential.https://github.com.username')
        Assert-True ($username.Output[0] -eq 'second') 'Username was not persisted.'
        $author = & $script:NativeAccountCommand -File git -Arguments @('-C', $script:Repo, 'var', 'GIT_AUTHOR_IDENT')
        $committer = & $script:NativeAccountCommand -File git -Arguments @('-C', $script:Repo, 'var', 'GIT_COMMITTER_IDENT')
        Assert-True ($author.Code -eq 0 -and $author.Output[0] -like 'second <202+second@users.noreply.github.com>*') `
            'Git resolved the wrong author identity.'
        Assert-True ($committer.Code -eq 0 -and $committer.Output[0] -like 'second <202+second@users.noreply.github.com>*') `
            'Git resolved the wrong committer identity.'
        $globalName = & $script:NativeAccountCommand -File git -Arguments @('config', '--global', '--get', 'user.name')
        Assert-True ($globalName.Code -eq 1) 'Repository mode changed global commit identity.'
        Assert-True (-not $env:GH_TOKEN) 'Temporary token environment leaked.'
    }
    Invoke-TestCase 'Git executes the pinned helper with spaces/apostrophes in executable path' {
        $result = "protocol=https`nhost=github.com`n`n" |
            git -C $script:Repo -c credential.interactive=false credential fill
        Assert-True ($LASTEXITCODE -eq 0) 'Git credential helper execution failed.'
        Assert-True ($result -contains 'username=second') 'Wrong helper username.'
        Assert-True ($result -contains 'password=fake-test-token') 'Helper did not provide the fixture token.'
        $config = Get-Content -LiteralPath (Join-Path $script:Repo '.git\config') -Raw
        Assert-True (-not $config.Contains('fake-test-token')) 'Token was persisted.'
    }
    Invoke-TestCase 'Missing account logs in and resumes while preserving global account and protocol' {
        $script:SavedAccounts = @('first')
        $script:Protocol = 'ssh'
        $beforeConfig = $env:GIT_CONFIG_GLOBAL
        $beforeSwitches = $script:SwitchCalls
        try {
            Invoke-GitHubAccountSwitch -Account second -Scope Repository -RepositoryPath $script:Repo -Remote origin
            Assert-True ($script:LoginCalls -eq 1 -and $script:LoginProtocol -eq 'ssh') 'Login did not preserve the protocol.'
            Assert-True ($script:Active -eq 'first' -and $script:SwitchCalls -eq $beforeSwitches + 1) 'Login changed global active account.'
            Assert-True ($env:GIT_CONFIG_GLOBAL -eq $beforeConfig) 'Global config environment was not restored.'
            Assert-True (-not (Test-Path -LiteralPath $script:LoginConfig)) 'Temporary login config was not removed.'
            $setup = & $script:NativeAccountCommand -File git -Arguments @('config', '--global', '--get', 'test.loginSetup')
            Assert-True ($setup.Code -eq 1) 'Login setup escaped the temporary global config.'
        }
        finally { $script:Protocol = 'https' }
    }
    Invoke-TestCase 'Wrong browser account is rejected and previous account restored' {
        $script:LoginAccount = 'first'
        try {
            Assert-SwitchFails -Account third -Expected "was not added"
            Assert-True ($script:Active -eq 'first') 'Wrong browser login was left active.'
        }
        finally { $script:LoginAccount = 'second' }
    }
    Invoke-TestCase 'Cancelled login restores previous global account and cleans temporary config' {
        $script:LoginFailure = $true
        $script:LoginAccount = 'third'
        $beforeConfig = $env:GIT_CONFIG_GLOBAL
        try {
            Assert-SwitchFails -Account third -Expected 'cancelled'
            Assert-True ($script:Active -eq 'first') 'Cancelled login changed the active account.'
            Assert-True ($env:GIT_CONFIG_GLOBAL -eq $beforeConfig) 'Cancelled login leaked config environment.'
            Assert-True (-not (Test-Path -LiteralPath $script:LoginConfig)) 'Cancelled login left temporary config behind.'
        }
        finally {
            $script:LoginFailure = $false
            $script:LoginAccount = 'second'
            $script:SavedAccounts = @('first', 'second')
        }
    }
    Invoke-TestCase 'First-ever login supports an empty host account list' {
        $script:SavedAccounts = @()
        $script:Active = ''
        try {
            Invoke-GitHubAccountSwitch -Account second -Scope Repository -RepositoryPath $script:Repo -Remote origin
            Assert-True ($script:Active -eq 'second') 'First login was not retained as the initial active account.'
        }
        finally {
            $script:SavedAccounts = @('first', 'second')
            $script:Active = 'first'
        }
    }
    Invoke-TestCase 'Expired or inaccessible credential fails before configuration' {
        $script:TokenFailure = $true
        try { Assert-SwitchFails -Expected 'Cannot access' } finally { $script:TokenFailure = $false }
    }
    Invoke-TestCase 'Credential identity mismatch is rejected and environment restored' {
        $script:WrongIdentity = $true
        try { Assert-SwitchFails -Expected 'different account' } finally { $script:WrongIdentity = $false }
        Assert-True (-not $env:GH_TOKEN) 'Temporary token leaked after identity failure.'
    }
    Invoke-TestCase 'Missing or invalid numeric GitHub IDs cannot produce a commit email' {
        $script:InvalidProfile = $true
        try {
            foreach ($id in @($null, 0, -1, 'not-an-id')) {
                $script:InvalidId = $id
                Assert-SwitchFails -Expected 'numeric account ID'
            }
            $email = & $script:NativeAccountCommand -File git `
                -Arguments @('-C', $script:Repo, 'config', '--local', '--get', 'user.email')
            Assert-True ($email.Output[0] -eq '202+second@users.noreply.github.com') 'Invalid profile changed commit email.'
            Assert-True (-not $env:GH_TOKEN) 'Invalid profile leaked temporary token environment.'
        }
        finally { $script:InvalidProfile = $false }
    }
    Invoke-TestCase 'Network/API failure is explicit' {
        $script:ApiFailure = $true
        try { Assert-SwitchFails -Expected 'could not verify' } finally { $script:ApiFailure = $false }
    }
    Invoke-TestCase 'Repository write denial is rejected' {
        $script:Permission = 'false'
        try { Assert-SwitchFails -Expected 'push permission' } finally { $script:Permission = 'true' }
    }
    Invoke-TestCase 'GH_TOKEN overrides including empty values are removed without exposing them' {
        foreach ($value in @('fake-env-secret', '')) {
            $env:GH_TOKEN = $value
            $messages = @(Invoke-GitHubAccountSwitch -Account second -Scope Repository `
                -RepositoryPath $script:Repo -Remote origin 6>&1)
            Assert-True (-not (Test-Path -LiteralPath Env:\GH_TOKEN)) 'GH_TOKEN was not removed.'
            Assert-True (-not (($messages -join '') -match 'fake-env-secret|fake-test-token')) 'Token material leaked.'
            Assert-True ($script:Selected -eq 'second') 'Saved account was not used after removing the override.'
        }
    }
    Invoke-TestCase 'GH_TOKEN stays removed if subsequent credential verification fails' {
        $env:GH_TOKEN = 'fake-env-secret'
        $script:TokenFailure = $true
        try {
            Assert-SwitchFails -Expected 'Cannot access'
            Assert-True (-not (Test-Path -LiteralPath Env:\GH_TOKEN)) 'Failed verification restored the unwanted override.'
        }
        finally { $script:TokenFailure = $false }
    }
    Invoke-TestCase 'Other token overrides still require explicit resolution' {
        foreach ($name in @('GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN')) {
            [Environment]::SetEnvironmentVariable($name, 'fixture-override', 'Process')
            try { Assert-SwitchFails -Expected "$name is set" }
            finally { Remove-Item -LiteralPath "Env:\$name" }
        }
    }
    Invoke-TestCase 'Author and committer environment overrides are rejected' {
        foreach ($name in @('GIT_AUTHOR_NAME', 'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL', 'EMAIL')) {
            [Environment]::SetEnvironmentVariable($name, 'fixture-override', 'Process')
            try { Assert-SwitchFails -Expected "$name is set" }
            finally { Remove-Item -LiteralPath "Env:\$name" }
        }
    }
    Invoke-TestCase 'Empty author overrides are rejected rather than producing invalid Git identities' {
        $env:GIT_AUTHOR_NAME = ''
        try { Assert-SwitchFails -Expected 'GIT_AUTHOR_NAME is set' }
        finally { Remove-Item -LiteralPath Env:\GIT_AUTHOR_NAME }
    }
    Invoke-TestCase 'Repository identity overrides are rejected rather than ignored' {
        foreach ($key in @('author.name', 'author.email', 'committer.name', 'committer.email')) {
            git -C $script:Repo config --local $key fixture-override
            try { Assert-SwitchFails -Expected "'$key' overrides" }
            finally { git -C $script:Repo config --local --unset-all $key }
        }
    }
    Invoke-TestCase 'Switching repository account changes future author and committer together' {
        try {
            Invoke-GitHubAccountSwitch -Account first -Scope Repository -RepositoryPath $script:Repo -Remote origin
            foreach ($variable in @('GIT_AUTHOR_IDENT', 'GIT_COMMITTER_IDENT')) {
                $actual = & $script:NativeAccountCommand -File git -Arguments @('-C', $script:Repo, 'var', $variable)
                Assert-True ($actual.Code -eq 0 -and $actual.Output[0] -like 'first <101+first@users.noreply.github.com>*') `
                    "Git did not update $variable on switch."
            }
        }
        finally {
            Invoke-GitHubAccountSwitch -Account second -Scope Repository -RepositoryPath $script:Repo -Remote origin
        }
    }
    Invoke-TestCase 'Pinned helper refuses token overrides introduced after setup' {
        $env:GH_TOKEN = 'fake-env-secret'
        try {
            $denied = "protocol=https`nhost=github.com`n`n" |
                git -C $script:Repo credential fill 2>&1
            Assert-True ($LASTEXITCODE -ne 0) 'Credential helper accepted an environment override.'
            Assert-True (-not (($denied -join '') -match 'fake-env-secret|fake-test-token')) 'Credential material leaked.'
        }
        finally { Remove-Item Env:\GH_TOKEN }
    }
    Invoke-TestCase 'Nonrepository path is rejected' {
        $message = ''
        try {
            Invoke-GitHubAccountSwitch -Account second -Scope Repository -RepositoryPath $temporary -Remote origin
        }
        catch { $message = $_.Exception.Message }
        Assert-True ($message -like '*working tree*') 'Nonrepository path was accepted.'
    }
    Invoke-TestCase 'Missing remote is rejected' {
        $message = ''
        try {
            Invoke-GitHubAccountSwitch -Account second -Scope Repository -RepositoryPath $script:Repo -Remote absent
        }
        catch { $message = $_.Exception.Message }
        Assert-True ($message -like '*missing or unreadable*') 'Missing remote was accepted.'
    }
    Invoke-TestCase 'SSH remote is rejected, not rewritten' {
        git -C $script:Repo remote set-url origin 'git@github.com:owner/example.git'
        try { Assert-SwitchFails -Expected 'plain https' }
        finally { git -C $script:Repo remote set-url origin 'https://github.com/owner/example.git' }
    }
    Invoke-TestCase 'Multiple push URLs are rejected' {
        git -C $script:Repo config --add remote.origin.pushurl https://github.com/owner/one.git
        git -C $script:Repo config --add remote.origin.pushurl https://github.com/owner/two.git
        try { Assert-SwitchFails -Expected 'exactly one' }
        finally { git -C $script:Repo config --unset-all remote.origin.pushurl }
    }
    Invoke-TestCase 'HTTP Authorization overrides are rejected' {
        git -C $script:Repo config http.https://github.com/.extraHeader 'Authorization: fake-value'
        try { Assert-SwitchFails -Expected 'extraHeader' }
        finally { git -C $script:Repo config --unset-all http.https://github.com/.extraHeader }
    }
    Invoke-TestCase 'Repository write failure restores an existing helper list including its empty reset' {
        $before = & $script:NativeAccountCommand -File git `
            -Arguments @('-C', $script:Repo, 'config', '--local', '--get-all', 'credential.https://github.com.helper')
        $script:FailWrite = $true
        Assert-SwitchFails -Expected 'Could not write'
        $after = & $script:NativeAccountCommand -File git `
            -Arguments @('-C', $script:Repo, 'config', '--local', '--get-all', 'credential.https://github.com.helper')
        Assert-True (($before.Output | ConvertTo-Json -Compress) -ceq ($after.Output | ConvertTo-Json -Compress)) `
            'Repository helper rollback changed the previous values.'
    }
    Invoke-TestCase 'Identity write failure restores both credentials and previous name/email' {
        $keys = @('credential.https://github.com.helper', 'credential.https://github.com.username', 'user.name', 'user.email')
        $before = @{}
        foreach ($key in $keys) {
            $before[$key] = (& $script:NativeAccountCommand -File git `
                -Arguments @('-C', $script:Repo, 'config', '--local', '--get-all', $key)).Output
        }
        $script:FailWriteKey = 'user.email'
        Assert-SwitchFails -Account first -Expected 'Could not write'
        foreach ($key in $keys) {
            $after = & $script:NativeAccountCommand -File git `
                -Arguments @('-C', $script:Repo, 'config', '--local', '--get-all', $key)
            Assert-True (($after.Output | ConvertTo-Json -Compress) -ceq ($before[$key] | ConvertTo-Json -Compress)) `
                "Rollback failed for $key after a partial identity update."
        }
    }
    Invoke-TestCase 'Failed write restores previous config and active global account' {
        $script:FailWrite = $true
        Assert-SwitchFails -Scope Global -Expected 'Could not write'
        Assert-True ($script:Active -eq 'first') 'Global account rollback failed.'
        $value = & $script:NativeAccountCommand -File git `
            -Arguments @('config', '--global', '--get-all', 'credential.https://github.com.helper')
        Assert-True ($value.Code -eq 1) 'Global config rollback failed.'
        foreach ($key in @('user.name', 'user.email')) {
            $identity = & $script:NativeAccountCommand -File git -Arguments @('config', '--global', '--get', $key)
            Assert-True ($identity.Code -eq 1) 'Failed global switch left commit identity behind.'
        }
    }
    Invoke-TestCase 'Missing account in global mode logs in then selects the requested account' {
        $script:LoginAccount = 'third'
        try {
            Invoke-GitHubAccountSwitch -Account third -Scope Global -RepositoryPath $script:Repo -Remote origin
            Assert-True ($script:Active -eq 'third') 'New global account was not selected.'
        }
        finally {
            $script:LoginAccount = 'second'
            $script:Active = 'first'
        }
    }
    Invoke-TestCase 'Global selection updates gh without replacing local repository pins' {
        Invoke-GitHubAccountSwitch -Account first -Scope Global -RepositoryPath $script:Repo -Remote origin
        Assert-True ($script:Active -eq 'first') 'Global active account incorrect.'
        $local = & $script:NativeAccountCommand -File git `
            -Arguments @('-C', $script:Repo, 'config', '--get', 'credential.https://github.com.username')
        Assert-True ($local.Output[0] -eq 'second') 'Global switch overwrote local pin.'
        $global = "protocol=https`nhost=github.com`n`n" |
            git -C $temporary -c credential.interactive=false credential fill
        Assert-True ($LASTEXITCODE -eq 0 -and $global -contains 'username=first') `
            'Global credential helper did not select the account outside the pinned repository.'
        $globalEmail = & $script:NativeAccountCommand -File git -Arguments @('config', '--global', '--get', 'user.email')
        Assert-True ($globalEmail.Output[0] -eq '101+first@users.noreply.github.com') 'Global email was not updated.'
        $localAuthor = & $script:NativeAccountCommand -File git -Arguments @('-C', $script:Repo, 'var', 'GIT_AUTHOR_IDENT')
        Assert-True ($localAuthor.Output[0] -like 'second <202+second@users.noreply.github.com>*') `
            'Global switch changed local commit identity.'
    }
    Write-Host "$script:Passed account-switch tests passed. No real GitHub credentials or configuration were changed."
}
finally {
    $env:GIT_CONFIG_GLOBAL = $oldGlobal
    $env:GIT_CONFIG_NOSYSTEM = $oldNoSystem
    foreach ($name in $environmentNames) {
        if ($null -eq $oldEnvironment[$name]) {
            if (Test-Path -LiteralPath "Env:\$name") {
                Remove-Item -LiteralPath "Env:\$name"
            }
        }
        else {
            [Environment]::SetEnvironmentVariable($name, $oldEnvironment[$name], 'Process')
        }
    }
    # This is the unique test directory created above, never a repository/user root.
    if (Test-Path -LiteralPath $temporary) {
        Remove-Item -LiteralPath $temporary -Recurse -Force
    }
}
