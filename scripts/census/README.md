# Native capability bootstrap — RDTE candidate

Requires an existing Windows PowerShell 5.1 or PowerShell 7 session and approved script execution. No installation, admin access, Office COM, Git executable or programmatic repository access is required for the passive bootstrap.

Keep the three PowerShell scripts together. Verify the supplied SHA256SUMS.txt against the exact reviewed CI artifact and follow local approval/signing requirements. Do not change execution policy or remove trust metadata to run the package.

```powershell
.\Bootstrap-Census.ps1
.\Bootstrap-Census.ps1 -LocalTests -ArchiveTest
```

Only where explicitly authorized, add `-DotNetReadTest` or `-EseTest` (ESE uses dynamic compilation and creates temporary database/log files). To inspect a selected closed local PST export, supply `-PstPath` and optionally `-PstRootTest`. This is bounded structural inspection only, not extraction. The output remains local unless release is separately approved.

For a single authorized HTTPS HEAD probe, specify `-HttpsEndpoint` explicitly. This never tests authenticated inference. For a designated GitLab project, `-GitLabBaseUri` and `-GitLabProjectId` do nothing by themselves: `-GitLabAuthorizedRead` enables limited read-only REST requests. If using an approved token, collect it with `Read-Host -AsSecureString` and pass the resulting SecureString as `-GitLabAccessToken`. Never embed credentials in source or arguments as plaintext. No SSH connections, writes, downloads of source, model submissions, or pipeline starts occur automatically. Stop on denied operations.

Results distinguish installed components, limited functional evidence, untested operations, and failures. No provider is automatically activated. Native Windows CI and manually simulated Constrained Language Mode are supporting development evidence, not actual endpoint-control or operational admission. The GitLab fixture checks do not prove live service access.

This package is a diagnostic bootstrap only, not a complete agent runtime, PST parser or approved deployment release.
