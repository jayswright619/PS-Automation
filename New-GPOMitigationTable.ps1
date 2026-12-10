#!/usr/bin/env pwsh
<#
.SYNOPSIS
Generates a GPO migration table (.migtable) by auto-mapping well-known built-in
security principals and known Gates Edge custom groups between a source and
target domain.

.DESCRIPTION
Produces a .migtable XML file (GPMC MigrationTable schema) ready to pass to
Import-GPOBaseline.ps1 -MigrationTable. This is a purely local operation - unlike
every other script in this repo, it does not connect to any VM or Hyper-V host.

Covers three categories of security principal automatically:
  1. Universal/local built-ins (Administrators, Users, Guests, NETWORK SERVICE,
     LOCAL SERVICE, SERVICE, Local account, Remote Desktop Users) - identical on
     every machine, mapped with DestinationSameAsSource.
  2. Domain-relative built-ins (Domain Admins, Domain Users, Domain Computers,
     Domain Guests, Domain Controllers, Enterprise Admins, Schema Admins, Group
     Policy Creator Owners, Cert Publishers, RAS and IAS Servers) - mapped as
     "<SourceDomainNetBIOS>\<Name>" -> "<TargetDomainNetBIOS>\<Name>".
  3. Known project-specific custom groups created by Configure-AD.ps1 (Folks-DA
     Team, Folks-GE Team, Folks-AZ Team, Gates Edge Users, Gates Edge Power
     Users, Gates Edge All Server Administrators, Gates Edge All Users) -
     mapped the same way as domain-relative built-ins.

Any principal not covered by the three lists above, or by -CustomGroupMap, is
NOT included in the output - this script does not scan GPO backup contents for
arbitrary/unknown referenced principals. Add such mappings via -CustomGroupMap,
or edit the generated file by hand, or extend the lists in this script.

.PARAMETER SourceDomain
FQDN of the domain the GPOs were originally backed up from (e.g. "security.local").
If not provided, -GPOBackupPath is used to auto-detect it from the backup's own
manifest.xml (the GPODomain field recorded automatically at backup time).

.PARAMETER GPOBackupPath
Path to a GPO backup's "GPOs" folder (or a parent folder containing one),
used to auto-detect -SourceDomain from manifest.xml when -SourceDomain isn't
supplied directly. Not required if -SourceDomain is given explicitly.

.PARAMETER TargetDomain
FQDN of the domain the GPOs are being imported into (e.g. "basemute.local").

.PARAMETER CustomGroupMap
Optional hashtable of one-off Source -> Destination name mappings for groups
not already covered by the built-in lists, e.g. @{ "OldName" = "NewName" }.

.PARAMETER OutputPath
Path to write the resulting .migtable file. Defaults to ".\migration.migtable"
in the current directory.

.EXAMPLE
./New-GPOMigrationTable.ps1 -SourceDomain "security.local" -TargetDomain "basemute.local" -OutputPath "./basemute-migration.migtable"

.EXAMPLE
./New-GPOMigrationTable.ps1 -GPOBackupPath "../Artifacts/DoD Windows 11 v2r6/GPOs" -TargetDomain "basemute.local"
#>

[CmdletBinding()]
param(
    [string]$SourceDomain,
    [string]$GPOBackupPath,

    [Parameter(Mandatory=$true)]
    [string]$TargetDomain,

    [hashtable]$CustomGroupMap = @{},

    [string]$OutputPath = ".\migration.migtable"
)

$ErrorActionPreference = "Stop"

# -----------------------------------------------------------------------------
# Known principal lists - data-driven on purpose. Add newly-identified groups
# here (or pass -CustomGroupMap for one-off cases) rather than adding new code
# paths; every entry in a given list is handled identically.
# -----------------------------------------------------------------------------

# Universal/local built-ins: identical name on every machine/domain, no translation needed.
$UniversalBuiltIns = @(
    "Administrators",
    "Users",
    "Guests",
    "NETWORK SERVICE",
    "LOCAL SERVICE",
    "SERVICE",
    "Local account",
    "Remote Desktop Users"
)

# Domain-relative built-ins: same group name, but the NetBIOS domain prefix must change.
$DomainRelativeBuiltIns = @(
    "Domain Admins",
    "Domain Users",
    "Domain Computers",
    "Domain Guests",
    "Domain Controllers",
    "Enterprise Admins",
    "Schema Admins",
    "Group Policy Creator Owners",
    "Cert Publishers",
    "RAS and IAS Servers"
)

# Known project-specific custom groups created by Configure-AD.ps1 / Set-ActiveDirectory.
# Treated the same as domain-relative built-ins (NetBIOS prefix swap).
$KnownCustomGroups = @(
    "Folks-DA Team",
    "Folks-GE Team",
    "Folks-AZ Team",
    "Gates Edge Users",
    "Gates Edge Power Users",
    "Gates Edge All Server Administrators",
    "Gates Edge All Users"
)

function Get-NetBIOSName {
    param([Parameter(Mandatory=$true)][string]$DomainFqdn)
    ($DomainFqdn -split '\.')[0].ToUpper()
}

try {
    # -------------------------------------------------------------------
    # Resolve the source domain
    # -------------------------------------------------------------------
    if (-not $SourceDomain) {
        if (-not $GPOBackupPath) {
            throw "Either -SourceDomain or -GPOBackupPath must be provided."
        }

        Write-Debug "Auto-detecting source domain from GPO backup metadata under: $GPOBackupPath"

        # Accept either the manifest.xml file itself, or a folder to search under
        # (the GPOs folder, or a parent containing multiple GPO package folders).
        $manifestPath = if ((Split-Path $GPOBackupPath -Leaf) -eq 'manifest.xml') {
            $GPOBackupPath
        } else {
            Get-ChildItem -Path $GPOBackupPath -Filter 'manifest.xml' -Recurse -ErrorAction SilentlyContinue |
                Select-Object -First 1 -ExpandProperty FullName
        }

        if (-not $manifestPath -or -not (Test-Path $manifestPath)) {
            throw "Could not find manifest.xml under '$GPOBackupPath' to auto-detect -SourceDomain. Supply -SourceDomain explicitly instead."
        }

        [xml]$manifestXml = Get-Content -Path $manifestPath -Raw
        $ns = New-Object System.Xml.XmlNamespaceManager($manifestXml.NameTable)
        $ns.AddNamespace('m', 'http://www.microsoft.com/GroupPolicy/GPOOperations/Manifest')
        $domainNode = $manifestXml.SelectSingleNode('//m:BackupInst[1]/m:GPODomain', $ns)

        if (-not $domainNode -or -not $domainNode.InnerText) {
            throw "manifest.xml at '$manifestPath' did not contain a GPODomain value. Supply -SourceDomain explicitly instead."
        }

        $SourceDomain = $domainNode.InnerText
        Write-Debug "Detected source domain from manifest: $SourceDomain"
    }

    $sourceNetBIOS = Get-NetBIOSName $SourceDomain
    $targetNetBIOS = Get-NetBIOSName $TargetDomain

    Write-Debug "Source domain: $SourceDomain ($sourceNetBIOS)"
    Write-Debug "Target domain: $TargetDomain ($targetNetBIOS)"

    # -------------------------------------------------------------------
    # Build the mapping list
    # -------------------------------------------------------------------
    $mappings = [System.Collections.Generic.List[hashtable]]::new()

    foreach ($name in $UniversalBuiltIns) {
        $mappings.Add(@{ Source = $name; SameAsSource = $true })
    }

    foreach ($name in ($DomainRelativeBuiltIns + $KnownCustomGroups)) {
        $mappings.Add(@{
            Source = "$sourceNetBIOS\$name"
            Destination = "$targetNetBIOS\$name"
        })
    }

    foreach ($key in $CustomGroupMap.Keys) {
        $mappings.Add(@{
            Source = $key
            Destination = $CustomGroupMap[$key]
        })
    }

    Write-Debug "Generated $($mappings.Count) migration table entries"

    # -------------------------------------------------------------------
    # Write the .migtable XML (GPMC MigrationTable schema).
    # GPMC itself always writes these as UTF-16, so we match that explicitly -
    # XmlDocument.Save(path) would otherwise silently emit UTF-8 regardless of
    # the declared encoding.
    # -------------------------------------------------------------------
    $xmlDoc = New-Object System.Xml.XmlDocument

    $root = $xmlDoc.CreateElement("MigrationTable", "http://www.microsoft.com/GroupPolicy/GPOOperations/MigrationTable")
    $root.SetAttribute("xmlns:xsd", "http://www.w3.org/2001/XMLSchema")
    $root.SetAttribute("xmlns:xsi", "http://www.w3.org/2001/XMLSchema-instance")
    $xmlDoc.AppendChild($root) | Out-Null

    foreach ($mapping in $mappings) {
        $mappingNode = $xmlDoc.CreateElement("Mapping", $root.NamespaceURI)

        $typeNode = $xmlDoc.CreateElement("Type", $root.NamespaceURI)
        $typeNode.InnerText = "Unknown"
        $mappingNode.AppendChild($typeNode) | Out-Null

        $sourceNode = $xmlDoc.CreateElement("Source", $root.NamespaceURI)
        $sourceNode.InnerText = $mapping.Source
        $mappingNode.AppendChild($sourceNode) | Out-Null

        if ($mapping.SameAsSource) {
            $destNode = $xmlDoc.CreateElement("DestinationSameAsSource", $root.NamespaceURI)
        } else {
            $destNode = $xmlDoc.CreateElement("Destination", $root.NamespaceURI)
            $destNode.InnerText = $mapping.Destination
        }
        $mappingNode.AppendChild($destNode) | Out-Null

        $root.AppendChild($mappingNode) | Out-Null
    }

    $writerSettings = New-Object System.Xml.XmlWriterSettings
    $writerSettings.Encoding = [System.Text.Encoding]::Unicode
    $writerSettings.Indent = $true
    $resolvedOutputPath = [System.IO.Path]::GetFullPath($OutputPath, (Get-Location).Path)
    $writer = [System.Xml.XmlWriter]::Create($resolvedOutputPath, $writerSettings)
    try {
        $xmlDoc.Save($writer)
    } finally {
        $writer.Close()
    }

    Write-Debug "Migration table written to: $resolvedOutputPath"

    return @{
        Success = $true
        Message = "Migration table generated successfully with $($mappings.Count) mappings"
        OutputPath = $resolvedOutputPath
        SourceDomain = $SourceDomain
        TargetDomain = $TargetDomain
        MappingsGenerated = $mappings.Count
        Categories = @{
            UniversalBuiltIns = $UniversalBuiltIns.Count
            DomainRelativeBuiltIns = $DomainRelativeBuiltIns.Count
            KnownCustomGroups = $KnownCustomGroups.Count
            CustomGroupMapEntries = $CustomGroupMap.Count
        }
    }

} catch {
    Write-Debug "Migration table generation failed: $($_.Exception.Message)"
    Write-Error "Migration table generation failed: $($_.Exception.Message)"
    return @{
        Success = $false
        Message = "Migration table generation failed: $($_.Exception.Message)"
        Error = $_.Exception.Message
    }
}
