# PS-Automation

PowerShell scripts for infrastructure as code (IaC). No cloud provider or
account is required for the included example.

## Example: ensure a directory exists

`scripts/Ensure-Directory.ps1` creates a local directory, including missing
parents, and leaves an existing directory unchanged. It fails if the path is
already a file.

Run with PowerShell 7 or later:

```powershell
./scripts/Ensure-Directory.ps1 -Path ./infrastructure
```

Preview the change without creating anything:

```powershell
./scripts/Ensure-Directory.ps1 -Path ./infrastructure -WhatIf
```

Use an appropriate path and permissions for the target machine. Future scripts
can add provider-specific requirements and usage alongside their documentation.

## Tests

With the Pester module available, run:

```powershell
Invoke-Pester ./tests
```
