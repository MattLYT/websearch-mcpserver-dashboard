[CmdletBinding()]
param()

. (Join-Path $PSScriptRoot 'Common.ps1')
Import-WebSearchUserEnvironment
$python = (Get-Command python.exe -ErrorAction Stop).Source
& $python (Join-Path $PSScriptRoot 'password_dialog.py')
if ($LASTEXITCODE -ne 0) { throw 'The local password dialog could not start. Python with tkinter and PyYAML is required.' }
