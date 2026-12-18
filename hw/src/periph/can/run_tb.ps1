# SPDX-License-Identifier: Apache-2.0
# Mixed language requires Questa. Operates only on simulator files.
param([string]$OutDir = (Join-Path $env:TEMP 'askorv32-can-sim'))
$ErrorActionPreference = 'Stop'
$d = $PSScriptRoot
[void](New-Item -ItemType Directory -Force -Path $OutDir)
Push-Location $OutDir
try {
    if (!(Test-Path work)) { & vlib work; if ($LASTEXITCODE) {throw 'vlib failed'} }
    $src = 'can_pkg','can_controller_pkg','edge_detector','synchronizer','can_prescaler','can_btl','can_bsp','can_controller'
    $vhdl = $src | ForEach-Object {Join-Path $d "noasic/src/$_.vhd"}
    & vcom -93 @vhdl (Join-Path $d can_phy.vhd)
    if ($LASTEXITCODE) {throw 'vcom failed'}
    & vlog -sv (Join-Path $d can.sv) (Join-Path $d tb_can.sv) (Join-Path $d tb_can_mmio.sv)
    if ($LASTEXITCODE) {throw 'vlog failed'}
    foreach ($test in 'tb_can_mmio','tb_can') {
        $log = & vsim -c -do 'run -all; quit -force' $test
        $rc = $LASTEXITCODE
        $log
        $pass = if ($test -eq 'tb_can_mmio') {'PASS: CAN MMIO'} else {'PASS: Two nodes'}
        if ($rc -or !($log -match $pass) -or ($log -match '\*\* (Fatal|Error):')) {throw "$test failed"}
    }
} finally { Pop-Location }
