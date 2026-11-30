# Public synthetic Windows directory-rights compatibility test.
# Run only on a disposable standard GitHub-hosted Windows VM.
# No existing ACL, logon policy, service or real account is modified.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:OS -ne 'Windows_NT') {
    throw 'requires_disposable_windows_runner'
}
$reportPath = Join-Path $env:RUNNER_TEMP 'windows-directory-rights-report.json'
if (Test-Path -LiteralPath $reportPath) { throw 'report_path_occupied' }
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
if ($identity.IsSystem -or -not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'requires_admitted_non_system_administrator'
}
$owner = $identity.User
$system = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
$admins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
$suffix = [Guid]::NewGuid().ToString('N').Substring(0,12)
$userName = 'rdte' + $suffix
$root = Join-Path $env:RUNNER_TEMP ('directory-rights-' + $suffix)
$report = [ordered]@{
    schema='public.windows-directory-rights/v1'; synthetic_only=$true
    product_tested=$false; checks=[ordered]@{}; observations=[ordered]@{}
    cleanup=[ordered]@{}; status='FAIL'
}
$stage = 'admission'
$ownedAccount = $false
$ownedRoot = $false
$password = $null
$credential = $null

function Require([string]$Name, [bool]$Value) {
    $report.checks[$Name] = $(if ($Value) {'PASS'} else {'FAIL'})
    if (-not $Value) { throw ('check_failed:' + $Name) }
}
function Grant-Exact([string]$Path, [System.Security.Principal.SecurityIdentifier]$Subject, [System.Security.AccessControl.FileSystemRights]$Rights) {
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetOwner($owner)
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($sid in @($owner,$system,$admins)) {
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid,'FullControl','None','None','Allow')))
    }
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($Subject,$Rights,'None','None','Allow')))
    Set-Acl -LiteralPath $Path -AclObject $acl
    $actual = Get-Acl -LiteralPath $Path
    $rules = @($actual.GetAccessRules($true,$true,[System.Security.Principal.SecurityIdentifier]))
    $subjectRules = @($rules | Where-Object { $_.IdentityReference.Value -eq $Subject.Value })
    if (-not $actual.AreAccessRulesProtected -or $subjectRules.Count -ne 1 -or $subjectRules[0].IsInherited -or $subjectRules[0].AccessControlType -ne 'Allow') {
        throw 'fixture_acl_readback_failed'
    }
    # FileSystemAccessRule may automatically include SYNCHRONIZE for an allow.
    $mask = [int64]$subjectRules[0].FileSystemRights
    $expected = ([int64]$Rights -bor 0x100000)
    if ($mask -ne $expected) { throw 'fixture_mask_readback_failed' }
}
function Invoke-Subject([string]$Operation, [string]$Path, [string]$Destination='') {
    # Fixed test program, no credential material in child arguments or logs.
    $child = @'
$ErrorActionPreference = 'Stop'
$id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$p = New-Object System.Security.Principal.WindowsPrincipal($id)
if ($id.User.Value -ne '__SID__' -or $id.IsSystem -or $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) { exit 90 }
try {
    switch ('__OP__') {
        'identity' { }
        'create' { [void][System.IO.Directory]::CreateDirectory('__PATH__') }
        'delete' { [System.IO.Directory]::Delete('__PATH__',$false) }
        'rename' { [System.IO.Directory]::Move('__PATH__','__DEST__') }
        default { exit 91 }
    }
    exit 0
} catch {
    $e = $_.Exception
    while ($null -ne $e.InnerException) { $e = $e.InnerException }
    if ($e -is [System.UnauthorizedAccessException] -or (($e.HResult -band 0xffff) -eq 5)) { exit 77 }
    exit 92
}
'@
    $child = $child.Replace('__SID__',$subject.Value).Replace('__OP__',$Operation).Replace('__PATH__',$Path.Replace("'","''")).Replace('__DEST__',$Destination.Replace("'","''"))
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($child))
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $proc = Start-Process -FilePath $exe -ArgumentList @('-NoProfile','-NonInteractive','-EncodedCommand',$encoded) -WorkingDirectory (Join-Path $env:SystemRoot 'System32') -Credential $credential -PassThru
    try {
        if (-not $proc.WaitForExit(20000)) {
            $proc.Kill()
            [void]$proc.WaitForExit(5000)
            throw 'owned_child_timeout'
        }
        return $proc.ExitCode
    } finally { $proc.Dispose() }
}
try {
    $drive = New-Object System.IO.DriveInfo([System.IO.Path]::GetPathRoot($root))
    Require 'ntfs_owned_fixture_volume' ($drive.DriveFormat -eq 'NTFS')
    Require 'fresh_fixture_path' (-not (Test-Path -LiteralPath $root))
    Require 'fresh_synthetic_account' (-not (Get-LocalUser -Name $userName -ErrorAction SilentlyContinue))
    $stage = 'synthetic_account'
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $password = ConvertTo-SecureString (([Convert]::ToBase64String($bytes)) + 'Aa1!') -AsPlainText -Force
    [Array]::Clear($bytes,0,$bytes.Length)
    $ownedAccount = $true
    $stage = 'account_creation'
    # New-LocalUser limits Description to 48 characters; use a short constant.
    $account = New-LocalUser -Name $userName -Password $password -Description 'Disposable directory-rights test' -AccountNeverExpires
    $subject = $account.SID
    # Grant only membership in the standard built-in Users group for the owned account.
    $stage = 'ordinary_group_membership'
    $usersGroup = Get-LocalGroup -SID 'S-1-5-32-545'
    if (-not (Get-LocalGroupMember -Group $usersGroup | Where-Object { $_.SID.Value -eq $subject.Value })) {
        Add-LocalGroupMember -Group $usersGroup -Member $account
    }
    $stage = 'credential_construction'
    $credential = New-Object System.Management.Automation.PSCredential(('.\' + $userName),$password)
    $stage = 'ordinary_token'
    Require 'ordinary_subject_token' ((Invoke-Subject 'identity' '') -eq 0)
    $stage = 'owned_directories'
    $ownedRoot = $true
    [void][System.IO.Directory]::CreateDirectory($root)
    $read = [System.Security.AccessControl.FileSystemRights]::ReadAndExecute
    $create = $read -bor [System.Security.AccessControl.FileSystemRights]::CreateDirectories
    $removeChild = $create -bor [System.Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles
    Grant-Exact $root $subject $read
    $createParent = Join-Path $root 'create-only'
    $deleteParent = Join-Path $root 'delete-child'
    $existing = Join-Path $createParent 'protected'
    $removable = Join-Path $deleteParent 'protected'
    foreach ($dir in @($createParent,$deleteParent,$existing,$removable)) { [void][System.IO.Directory]::CreateDirectory($dir) }
    Grant-Exact $createParent $subject $create
    Grant-Exact $deleteParent $subject $removeChild
    Grant-Exact $existing $subject $read
    Grant-Exact $removable $subject $read
    Require 'owned_acl_readback' $true
    $stage = 'native_io'
    $sibling = Join-Path $createParent 'new-sibling'
    $renamed = Join-Path $createParent 'renamed'
    Require 'create_sibling_positive_control' ((Invoke-Subject 'create' $sibling) -eq 0 -and (Test-Path -LiteralPath $sibling -PathType Container))
    Require 'protected_existing_rename_refused' ((Invoke-Subject 'rename' $existing $renamed) -eq 77 -and (Test-Path -LiteralPath $existing -PathType Container) -and -not (Test-Path -LiteralPath $renamed))
    Require 'protected_existing_delete_refused' ((Invoke-Subject 'delete' $existing) -eq 77 -and (Test-Path -LiteralPath $existing -PathType Container))
    # Positive control: observed effect of the explicit parent delete-child right.
    Require 'delete_child_positive_control' ((Invoke-Subject 'delete' $removable) -eq 0 -and -not (Test-Path -LiteralPath $removable))
    $report.observations['scope'] = 'owned_empty_ntfs_directories_only'
    $report.status = 'PASS_NATIVE_DIRECTORY_RIGHTS_ONLY'
} catch {
    $report['first_failure_stage'] = $stage
    $report['failure_class'] = $_.Exception.GetType().Name
    if ($_.Exception.Message -match '^check_failed:[a-z_]+$') { $report['first_failure'] = $_.Exception.Message }
} finally {
    $credential = $null
    if ($null -ne $password) { $password.Dispose() }
    if ($ownedRoot) {
        try { if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force } } catch {}
    }
    if ($ownedAccount) {
        try { if (Get-LocalUser -Name $userName -ErrorAction SilentlyContinue) { Remove-LocalUser -Name $userName } } catch {}
    }
    $report.cleanup['owned_path_absent'] = -not $ownedRoot -or -not (Test-Path -LiteralPath $root)
    $report.cleanup['owned_account_absent'] = -not $ownedAccount -or -not [bool](Get-LocalUser -Name $userName -ErrorAction SilentlyContinue)
    if (@($report.cleanup.Values | Where-Object { -not $_ }).Count -gt 0) { $report.status = 'FAIL_CLEANUP' }
    $json = $report | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($reportPath,$json,(New-Object System.Text.UTF8Encoding($false)))
    Write-Output $json
}
if ($report.status -ne 'PASS_NATIVE_DIRECTORY_RIGHTS_ONLY') { exit 1 }
