param([switch]$Integration, [string]$Device)
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath (Join-Path $PSScriptRoot '..')
function Invoke-BacaStep {
    param([string]$Program, [string[]]$Arguments)
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program gagal ($LASTEXITCODE)" }
}
Invoke-BacaStep 'flutter' @('pub', 'get')
Invoke-BacaStep 'dart' @('tool/fonts.dart')
Invoke-BacaStep 'dart' @('tool/trocr.dart')
New-Item -ItemType Directory -Force 'build/classes' | Out-Null
Invoke-BacaStep 'javac' @('--release','17','-encoding','UTF-8','-d','build/classes','android/app/src/main/java/com/example/readlyynes/Docx.java','tool/FixtureTest.java')
Invoke-BacaStep 'java' @('-ea','-cp','build/classes','FixtureTest')
Invoke-BacaStep 'dart' @('--enable-asserts','tool/check.dart')
Invoke-BacaStep 'flutter' @('analyze','--no-fatal-infos','--no-fatal-warnings')
Invoke-BacaStep 'flutter' @('test')
if ($Integration) {
    $files = @{ PDF='halaman.pdf'; SCAN='pindai.pdf'; WORD='campuran.docx' }
    $values = @{}
    foreach ($key in $files.Keys) {
        $path = Join-Path $PWD ('build/fixtures/' + $files[$key])
        $values[$key] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($path))
    }
    [IO.File]::WriteAllText((Join-Path $PWD 'build/fixtures.json'), ($values | ConvertTo-Json -Compress))
    $options = @('test','integration_test/reader_test.dart','--dart-define-from-file=build/fixtures.json')
    if ($Device) { $options += @('-d',$Device) }
    Invoke-BacaStep 'flutter' $options
    $scanOptions = @('test','integration_test/scanner_test.dart')
    if ($Device) { $scanOptions += @('-d',$Device) }
    Invoke-BacaStep 'flutter' $scanOptions
}
Invoke-BacaStep 'flutter' @('build','apk','--debug')
