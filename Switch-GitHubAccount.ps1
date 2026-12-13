#Requires -Version 7.3
<#
.SYNOPSIS
Sets Git HTTPS authentication and future commit identity for a GitHub account.
.EXAMPLE
.\Switch-GitHubAccount.ps1 -Account kkmalik89
.EXAMPLE
.\Switch-GitHubAccount.ps1 -Account kkmalik2 -Scope Global
.NOTES
HOW TO RUN
Run from the project root with PowerShell 7.3+ (pwsh).

Repository-only (default; leaves gh's active account unchanged):
    pwsh -File .\Switch-GitHubAccount.ps1 -Account kkmalik89

Global Git authentication and active gh account:
    pwsh -File .\Switch-GitHubAccount.ps1 -Account kkmalik2 -Scope Global

If the intended account has not been added, the script starts browser login.
Follow gh's device-code instructions and authorize the requested account
(use an InPrivate/incognito browser window if another account is signed in).
The script verifies the account and continues automatically.
An existing global gh account is restored after login. With no previous
account, the first login necessarily becomes gh's active account.

COMMIT IDENTITY
The selected scope also receives user.name = GitHub username and
user.email = <numeric-account-id>+<username>@users.noreply.github.com.
GitHub attributes commits through the email, not the credentials used to push.
This affects future commits only; existing commits are not amended or rewritten.
Global identity applies to all Git repositories without a more-specific identity,
not only GitHub repositories. Local identity settings override global settings.

Repository mode is the default and does not change gh's active account.
Only github.com HTTPS remotes are supported. No commit, push, or remote edit is performed.

GH_TOKEN OVERRIDE
The script removes GH_TOKEN from its current process, including an empty value,
because gh prioritizes it over saved account credentials. Its value is never shown.
Persistent User/Machine environment settings and saved gh logins are unchanged.
When using pwsh -File from another shell, the parent shell retains its environment;
remove GH_TOKEN there too before pushing, or run this script directly in PowerShell 7.
Other token/config/author overrides are still rejected for explicit resolution.

HOW TO CHECK WHICH ACCOUNT IS USED
Run the Git commands inside the repository you want to inspect.

Saved GitHub CLI accounts and the active account:
    gh auth status --hostname github.com

Actual account used by GitHub CLI API requests (including environment overrides):
    gh api --hostname github.com user --jq .login

Account pinned by this script for this repository:
    git config --local --get credential.https://github.com.username
No output means no local pin under this key; inherited settings may still apply.

Configured username/helper entries and their source files:
    git config --show-origin --get-all credential.https://github.com.username
    git config --show-origin --get-all credential.https://github.com.helper
Repository-local pins take precedence over this script's global pin. Helpers and
more-specific URL configuration can affect authentication; a username alone is
not proof of the token's identity. This script verifies identity when configuring.
Do not share config output without checking it for credentials from other tools.

Push destination (SSH remotes use SSH keys, not this HTTPS helper):
    git remote get-url --push origin
Check locally only: a manually configured URL could contain embedded credentials.

Commit author identity (NOT the account authenticating a GitHub push):
    git var GIT_AUTHOR_IDENT
    git var GIT_COMMITTER_IDENT
Configured identity and its source:
    git config --show-origin --get user.name
    git config --show-origin --get user.email
Explicit author/committer overrides, git -c, or commit --author can change identity.

Repository-only mode can intentionally use a different Git account from gh.
The browser and VS Code GitHub sign-in can also be separate from Git/gh.
Never use gh auth token, gh auth status --show-token, or git credential fill
just to identify an account: they can expose authentication tokens.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,99}$')]
    [string] $Account,

    [ValidateSet('Repository', 'Global')]
    [string] $Scope = 'Repository',

    [string] $RepositoryPath = (Get-Location).Path,

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.-]*$')]
    [string] $Remote = 'origin'
)

Set-StrictMode -Version Latest

function Invoke-AccountCommand {
    param([string] $File, [string[]] $Arguments)

    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $PSNativeCommandUseErrorActionPreference = $false
        $PSNativeCommandArgumentPassing = 'Standard'
        $output = @(& $File @Arguments 2>&1 | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    [pscustomobject]@{ Code = $code; Output = $output }
}

function Invoke-RequiredAccountCommand {
    param([string] $File, [string[]] $Arguments, [string] $Failure)

    $result = Invoke-AccountCommand -File $File -Arguments $Arguments
    if ($result.Code -ne 0) {
        # Native output can contain credential material or authenticated URLs.
        throw $Failure
    }
    return $result
}

function ConvertTo-ShellLiteral {
    param([string] $Value)
    return "'" + $Value.Replace("'", "'`"'`"'") + "'"
}

function Set-AccountGitValues {
    param([string[]] $Prefix, [string] $Key, [string[]] $Values)

    $removed = Invoke-AccountCommand -File git -Arguments ($Prefix + @('--unset-all', $Key))
    if ($removed.Code -notin @(0, 5)) {
        throw "Could not clear Git setting '$Key'. Check config permissions/locks."
    }
    foreach ($value in $Values) {
        $null = Invoke-RequiredAccountCommand -File git `
            -Arguments ($Prefix + @('--add', $Key, $value)) `
            -Failure "Could not write Git setting '$Key'."
    }
}

function Get-SavedGitHubAccounts {
    $status = Invoke-RequiredAccountCommand -File gh `
        -Arguments @('auth', 'status', '--hostname', 'github.com', '--json', 'hosts') `
        -Failure 'Could not read gh accounts. Install/update GitHub CLI and check connectivity.'
    try {
        $hosts = (($status.Output -join "`n") | ConvertFrom-Json).hosts
        $hostEntry = $hosts.PSObject.Properties['github.com']
        if ($hostEntry) {
            return @($hostEntry.Value | Where-Object { $null -ne $_ })
        }
    }
    catch {
        throw 'Unexpected gh account response. Update GitHub CLI; no Git configuration was changed.'
    }
}

function Invoke-AccountBrowserLogin {
    param([string] $Protocol)

    # Do not capture/pipeline interactive output: the user must see the device code.
    $PSNativeCommandUseErrorActionPreference = $false
    & gh auth login --hostname github.com --git-protocol $Protocol --skip-ssh-key --web
    if ($LASTEXITCODE -ne 0) {
        throw 'GitHub login failed or was cancelled. No repository credential settings were changed.'
    }
}

function Connect-MissingGitHubAccount {
    param([string] $Account, [AllowNull()][string] $PreviousAccount)

    $protocolResult = Invoke-RequiredAccountCommand -File gh `
        -Arguments @('config', 'get', 'git_protocol', '--host', 'github.com') `
        -Failure 'Could not read the current gh Git protocol. Repair gh configuration before logging in.'
    $protocol = ($protocolResult.Output -join '').Trim()
    if ($protocol -notin @('https', 'ssh')) {
        throw 'The configured gh Git protocol is unsupported. No login was started.'
    }
    Write-Host "Account '$Account' is not saved. Starting GitHub browser login."
    Write-Host "Authorize as '$Account'. Use an InPrivate/incognito window if your browser has another account."
    $previousGlobalConfig = [Environment]::GetEnvironmentVariable('GIT_CONFIG_GLOBAL', 'Process')
    $loginConfig = [IO.Path]::GetTempFileName()
    try {
        # gh login may offer to set up Git. Keep those writes out of real global config.
        $env:GIT_CONFIG_GLOBAL = $loginConfig
        Invoke-AccountBrowserLogin -Protocol $protocol
    }
    finally {
        try {
            if ($null -eq $previousGlobalConfig) {
                Remove-Item -LiteralPath Env:\GIT_CONFIG_GLOBAL -ErrorAction Stop
            }
            else {
                $env:GIT_CONFIG_GLOBAL = $previousGlobalConfig
            }
            Remove-Item -LiteralPath $loginConfig -Force -ErrorAction Stop
        }
        finally {
            if ($PreviousAccount) {
                $null = Invoke-RequiredAccountCommand -File gh `
                    -Arguments @('auth', 'switch', '--hostname', 'github.com', '--user', $PreviousAccount) `
                    -Failure "Login ended, but the prior gh account could not be restored. Run: gh auth switch --hostname github.com --user $PreviousAccount . No repository settings were changed."
            }
        }
    }
    $accounts = @(Get-SavedGitHubAccounts)
    if (@($accounts | Where-Object { $_.login -ieq $Account }).Count -ne 1) {
        throw "Login completed, but '$Account' was not added. The browser may have authorized another account. Rerun and authorize '$Account'. No repository settings were changed; newly saved logins were not removed."
    }
}

function Invoke-GitHubAccountSwitch {
    param(
        [string] $Account,
        [string] $Scope,
        [string] $RepositoryPath,
        [string] $Remote
    )

    $gh = Get-Command gh -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $null = Get-Command git -CommandType Application -ErrorAction Stop
    foreach ($name in @(
        'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN',
        'GIT_CONFIG_COUNT', 'GIT_CONFIG_PARAMETERS',
        'GIT_AUTHOR_NAME', 'GIT_AUTHOR_EMAIL', 'GIT_COMMITTER_NAME', 'GIT_COMMITTER_EMAIL', 'EMAIL'
    )) {
        if (Test-Path -LiteralPath "Env:\$name") {
            throw "$name is set. Remove the override in this terminal before switching; its value was not displayed."
        }
    }
    if (Test-Path -LiteralPath Env:\GH_TOKEN) {
        # gh prioritizes GH_TOKEN over saved accounts, which can select the wrong identity.
        # Remove it only from this process; never print it or alter persistent settings.
        Remove-Item -LiteralPath Env:\GH_TOKEN -ErrorAction Stop
        Write-Host 'Removed GH_TOKEN from the current process so saved GitHub account credentials can be used.'
    }

    $prefix = @('config', '--global')
    $repository = $null
    if ($Scope -eq 'Repository') {
        $resolved = (Resolve-Path -LiteralPath $RepositoryPath -ErrorAction Stop).Path
        $root = Invoke-RequiredAccountCommand -File git `
            -Arguments @('-C', $resolved, 'rev-parse', '--show-toplevel') `
            -Failure 'RepositoryPath must be inside a non-bare Git working tree (commits are not required).'
        $prefix = @('-C', $root.Output[0], 'config', '--local')
        $urls = Invoke-RequiredAccountCommand -File git `
            -Arguments @('-C', $resolved, 'remote', 'get-url', '--push', '--all', $Remote) `
            -Failure "Remote '$Remote' is missing or unreadable."
        if ($urls.Output.Count -ne 1) {
            throw 'The selected remote must have exactly one push URL. Multiple push destinations are not changed.'
        }
        $uri = $null
        if (-not [Uri]::TryCreate($urls.Output[0], [UriKind]::Absolute, [ref] $uri) -or
            $uri.Scheme -ne 'https' -or $uri.Host -ne 'github.com' -or
            -not $uri.IsDefaultPort -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
            $uri.AbsolutePath -notmatch '^/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/?$') {
            throw 'Use a plain https://github.com/OWNER/REPOSITORY.git push URL. SSH, embedded credentials, enterprise hosts, and URL parameters are not supported. No remote was changed.'
        }
        $owner = $Matches[1]
        $repoName = $Matches[2] -replace '\.git$', ''
        if ($owner -in @('.', '..') -or $repoName -in @('', '.', '..')) {
            throw 'The GitHub repository URL is invalid.'
        }
        $repository = "$owner/$repoName"
        $headers = Invoke-AccountCommand -File git `
            -Arguments @('-C', $resolved, 'config', '--get-urlmatch', 'http.extraHeader', $uri.AbsoluteUri)
        if ($headers.Code -notin @(0, 1)) {
            throw 'Could not inspect HTTP authentication overrides.'
        }
        if (@($headers.Output | Where-Object { $_ -match '^\s*Authorization\s*:' }).Count) {
            throw 'An HTTP Authorization extraHeader overrides credential helpers. Remove that override before switching.'
        }
        $worktree = Invoke-AccountCommand -File git `
            -Arguments @('-C', $resolved, 'config', '--get', 'extensions.worktreeConfig')
        if ($worktree.Code -notin @(0, 1)) {
            throw 'Could not inspect worktree configuration.'
        }
        if ($worktree.Output -contains 'true') {
            throw 'Per-worktree configuration is enabled. This script does not overwrite worktree-specific credential overrides.'
        }
        foreach ($identityKey in @('author.name', 'author.email', 'committer.name', 'committer.email')) {
            $override = Invoke-AccountCommand -File git `
                -Arguments @('-C', $resolved, 'config', '--get-all', $identityKey)
            if ($override.Code -notin @(0, 1)) {
                throw "Could not inspect commit identity override '$identityKey'."
            }
            if ($override.Code -eq 0) {
                throw "'$identityKey' overrides user.name/user.email. Remove or update that override before switching."
            }
        }
    }

    $accounts = @(Get-SavedGitHubAccounts)
    $active = @($accounts | Where-Object { $_.active })
    if ($active.Count -gt 1 -or ($accounts.Count -gt 0 -and $active.Count -ne 1)) {
        throw 'Could not determine one active gh account. Repair gh authentication first.'
    }
    $previousAccount = if ($active.Count) { $active[0].login } else { $null }
    $selected = @($accounts | Where-Object { $_.login -ieq $Account })
    if ($selected.Count -eq 0) {
        Connect-MissingGitHubAccount -Account $Account -PreviousAccount $previousAccount
        if (-not $previousAccount) {
            $previousAccount = $Account
            Write-Warning 'There was no previous gh account. This first login is now globally active; the Git credential pin still uses the selected scope.'
        }
    }
    elseif ($selected.Count -ne 1) {
        throw 'Duplicate saved gh account entries were returned. Repair gh authentication first.'
    }

    $tokenResult = Invoke-RequiredAccountCommand -File gh `
        -Arguments @('auth', 'token', '--hostname', 'github.com', '--user', $Account) `
        -Failure 'Cannot access the selected saved credential. Reauthenticate with gh auth login.'
    $token = ($tokenResult.Output -join "`n").Trim()
    if (-not $token -or $token -match '\s') {
        throw 'gh returned an invalid token response. No configuration was changed.'
    }
    try {
        # The token is passed to gh only through the temporary process environment.
        $env:GH_TOKEN = $token
        $identity = Invoke-RequiredAccountCommand -File gh `
            -Arguments @('api', '--hostname', 'github.com', 'user', '--jq', '{login: .login, id: .id}') `
            -Failure 'GitHub could not verify the selected credential. Check expiry, connectivity, or reauthenticate.'
        try {
            $profile = ($identity.Output -join "`n") | ConvertFrom-Json
            $validProfile = $profile.login -is [string] -and
                ($profile.id -is [int] -or $profile.id -is [long]) -and $profile.id -gt 0
        }
        catch {
            throw 'GitHub returned an invalid account identity. No Git configuration was changed.'
        }
        if (-not $validProfile) {
            throw 'GitHub did not return a valid username and numeric account ID. No Git configuration was changed.'
        }
        if ($profile.login -ine $Account) {
            throw 'The saved credential belongs to a different account. No configuration was changed.'
        }
        $commitName = $profile.login
        $commitEmail = "$($profile.id)+${commitName}@users.noreply.github.com"
        if ($repository) {
            $access = Invoke-RequiredAccountCommand -File gh `
                -Arguments @('api', '--hostname', 'github.com', "repos/$repository", '--jq', '.permissions.push') `
                -Failure 'Cannot inspect the repository with this account. Check the URL, access, token permissions, organization approval, and SSO authorization.'
            if (($access.Output -join '').Trim() -ne 'true') {
                throw 'GitHub did not report push permission for this account/token. Accept the collaborator invitation or obtain Write access before switching.'
            }
        }
    }
    finally {
        Remove-Item -LiteralPath Env:\GH_TOKEN -ErrorAction Stop
        $token = $null
        $tokenResult = $null
    }

    # Pin a username explicitly rather than relying on gh's globally active account.
    # Tokens are retrieved at Git request time and are never written to Git config.
    $ghPath = ConvertTo-ShellLiteral ($gh.Source.Replace('\', '/'))
    $shellAccount = ConvertTo-ShellLiteral $Account
    $helper = '!f() { [ "$1" = get ] || return 0; ' +
        'if [ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}${GH_ENTERPRISE_TOKEN:-}${GITHUB_ENTERPRISE_TOKEN:-}" ]; then ' +
        'echo "Account helper: remove GitHub token environment overrides." >&2; printf "quit=true\n"; return 1; fi; ' +
        'token=$(' + $ghPath + ' auth token --hostname github.com --user ' + $shellAccount +
        ') || { printf "quit=true\n"; return 1; }; ' +
        '[ -n "$token" ] || { printf "quit=true\n"; return 1; }; ' +
        'printf "username=%s\npassword=%s\n" ' + $shellAccount + ' "$token"; }; f'
    $desired = [ordered]@{
        'credential.https://github.com.helper' = @('', $helper)
        'credential.https://github.com.username' = @($Account)
        'user.name' = @($commitName)
        'user.email' = @($commitEmail)
    }
    $keys = @($desired.Keys)
    $saved = @{}
    foreach ($key in $keys) {
        $before = Invoke-AccountCommand -File git -Arguments ($prefix + @('--get-all', $key))
        if ($before.Code -notin @(0, 1)) {
            throw "Could not read Git setting '$key'. No configuration was changed."
        }
        $saved[$key] = @($before.Output)
    }
    $switchAttempted = $false
    try {
        if ($Scope -eq 'Global') {
            $switchAttempted = $true
            $null = Invoke-RequiredAccountCommand -File gh `
                -Arguments @('auth', 'switch', '--hostname', 'github.com', '--user', $Account) `
                -Failure 'Could not switch the active gh account.'
        }
        foreach ($key in $keys) {
            Set-AccountGitValues -Prefix $prefix -Key $key -Values $desired[$key]
        }
        foreach ($key in $keys) {
            $written = Invoke-RequiredAccountCommand -File git `
                -Arguments ($prefix + @('--get-all', $key)) `
                -Failure "Could not verify Git setting '$key'."
            $expected = $desired[$key]
            if (($written.Output | ConvertTo-Json -Compress) -cne ($expected | ConvertTo-Json -Compress)) {
                throw "Git setting '$key' did not persist as expected."
            }
        }
    }
    catch {
        $originalError = $_
        foreach ($key in $keys) {
            try {
                Set-AccountGitValues -Prefix $prefix -Key $key -Values $saved[$key]
            }
            catch {
                Write-Warning "Rollback failed for '$key'. Inspect Git configuration before pushing."
            }
        }
        if ($switchAttempted) {
            $restored = Invoke-AccountCommand -File gh `
                -Arguments @('auth', 'switch', '--hostname', 'github.com', '--user', $previousAccount)
            if ($restored.Code -ne 0) {
                Write-Warning 'Could not restore the previous active gh account.'
            }
        }
        throw $originalError
    }

    Write-Host "Configured $Scope Git HTTPS authentication for github.com as $Account."
    Write-Host "Configured $Scope future commit identity: $commitName <$commitEmail>."
    if ($Scope -eq 'Repository') {
        Write-Host "Verified GitHub push permission for $repository. gh remains active as $previousAccount."
        Write-Host 'This pin applies to github.com HTTPS remotes in this repository, including shared worktrees.'
    }
    else {
        Write-Host 'The active gh account was also switched. Repository-local pins still take precedence.'
        Write-Host 'Global commit identity affects all repositories; local identity or author/committer overrides can take precedence.'
    }
    Write-Host 'Existing commits were not changed. Check future authorship with git var GIT_AUTHOR_IDENT and git var GIT_COMMITTER_IDENT.'
    Write-Host 'No push was performed. Branch rules, token restrictions, SSH, HTTP auth overrides, and future access changes can still block a push.'
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-GitHubAccountSwitch -Account $Account -Scope $Scope `
            -RepositoryPath $RepositoryPath -Remote $Remote
    }
    catch {
        Write-Error -Message $_.Exception.Message -ErrorAction Continue
        exit 1
    }
}
