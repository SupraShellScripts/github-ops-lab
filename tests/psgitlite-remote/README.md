# Experimental remote DLE transport

This source-only candidate extends the existing local PSGitLite DLE checkpoint engine; it does not replace Git with a REST file service. Git smart HTTP v0 SHA-1 refs and full/delta packs are used. A workset is mapped to a dedicated ordinary remote branch `refs/heads/dle-<workset>` (lowercase identifiers). Local DLE refs remain `refs/airea51/dle/<workset>`. A fresh actor restores into a new isolated local repository and evaluates the existing DLE history; remote data never authorizes execution.

## Restricted-runtime contract

Windows PowerShell 5.1 with permitted built-in .NET APIs (FullLanguage); optional PowerShell 7. No git.exe, Python, COM, dynamic compilation, external executable, installation, administration, credential discovery or policy bypass is a runtime dependency. The test-only independent Git HTTP backend uses Git and Python. Default-deny authorization switches, explicit HTTPS repository URL, normal TLS/certificate/proxy trust, no redirects, no HTTP credential fallback. Local HTTP fixture exception is not exposed by the CLI and cannot carry credentials. Use only approved scopes and repositories; never put tokens in URLs, source, transcripts or command arguments as plaintext.

## Candidate CLI

After reviewing source and qualifying the host, use an explicitly designated DLE test repository. Collect an approved username/token through Get-Credential and keep the credential in memory. GitHub requires an appropriate token rather than an account password for Git HTTPS. GitLab authentication depends on the instance; an approved repository-scoped token is preferred.

~~~powershell
$credential = Get-Credential
$remote = 'https://git.example.invalid/group/project.git'
$cli = '.\tests\psgitlite-remote\Invoke-RemoteDle.ps1'
& $cli -Command Inspect -RemoteUri $remote -WorksetId demo -Credential $credential -AuthorizedRead
# Use the exact observed remote head as a compare-and-swap expectation.
# A new remote workset has an all-zero SHA-1 head.
& $cli -Command Publish -RemoteUri $remote -WorksetId demo -RepositoryPath .\local-dle -ExpectedRemoteHead ('0'*40) -Credential $credential -AuthorizedWrite
# Inspect again and use the exact advertised nonzero head to restore.
& $cli -Command Restore -RemoteUri $remote -WorksetId demo -DestinationPath .\fresh-dle -ExpectedRemoteHead '<observed-40-hex-head>' -Credential $credential -AuthorizedRead
~~~

No force push, ref deletion, automatic merge, overwrite of existing workspace, automatic execution of a baton, thin pack, SHA-256 object-format repository, general Git checkout, unrestricted repository clone, SSH or full protocol-v2 support. Bounded to 128 DLE commits, 640 pack objects, 1 MiB per object, 16 MiB expansion. A stale/conflicting or uncertain result requires observation and reconciliation; do not retry mutations blindly. Offline local DLE remains available if remote access is unqualified.

## RDTE scope

The native Git fixture exercises real smart HTTP protocol, exact commit OIDs, independent fsck, fast-forward/CAS, idempotency, fresh restore, and pending/verified effect semantics on GitHub-style and GitLab-style path layouts. This is not a real hosted GitLab/GitHub write qualification. Separate read-only probes attempt public service advertisements. Authenticated tests on each actual designated service, native private integration, controlled-host census and security admission remain required.
