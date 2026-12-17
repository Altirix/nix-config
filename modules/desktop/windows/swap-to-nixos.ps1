# Starts NixOS once, then shuts Windows down fully. NixOS resumes where it was.
# Run as administrator (modules/desktop/README.md, Switch to NixOS).
#
#   .\swap-to-nixos.ps1
#   .\swap-to-nixos.ps1 -Label 'Linux Boot Manager'

param(
  # The description of NixOS' firmware boot entry, as `bcdedit /enum firmware` shows it.
  [string]$Label = 'Linux Boot Manager'
)

$ErrorActionPreference = 'Stop'

# bcdedit prints one block for each firmware entry, with a blank line between the blocks.
$blocks = ((bcdedit /enum firmware) -join "`n") -split "`n`n"
$block = $blocks | Where-Object { $_ -match "(?m)^description\s+$([regex]::Escape($Label))\s*$" } | Select-Object -First 1
if (-not $block) {
  throw "No firmware boot entry named '$Label'. Check the names with: bcdedit /enum firmware"
}
$id = [regex]::Match($block, '(?m)^identifier\s+(\{[0-9a-fA-F-]+\})').Groups[1].Value

# One boot only, the firmware's default stays as it is.
bcdedit /set '{fwbootmgr}' bootsequence $id | Out-Null

# A full shutdown, because Fast Startup is off. NixOS can then mount this disk and boot it in a VM.
shutdown /s /t 0
