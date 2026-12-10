[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string] $Path
)

if (Test-Path -LiteralPath $Path -PathType Container) {
    return
}

if (Test-Path -LiteralPath $Path) {
    throw "Cannot create directory because the path already exists: $Path"
}

if ($PSCmdlet.ShouldProcess($Path, 'Create directory')) {
    New-Item -Path $Path -ItemType Directory -ErrorAction Stop | Out-Null
}
