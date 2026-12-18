# SPDX-License-Identifier: Apache-2.0
# Build a temporary JTAG/SRAM test image. This script never programs hardware.
param([string]$Toolchain, [switch]$SkipGowin)
$ErrorActionPreference='Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
if (!$Toolchain) {
    $Toolchain = (Get-ChildItem (Join-Path $env:ProgramFiles 'Eclipse/riscv-toolchain') -Directory -Filter 'xpack-riscv-none-elf-gcc-*' | Sort-Object Name | Select-Object -Last 1).FullName
}
$gcc = Join-Path $Toolchain 'bin/riscv-none-elf-gcc.exe'
$objcopy = Join-Path $Toolchain 'bin/riscv-none-elf-objcopy.exe'
$nm = Join-Path $Toolchain 'bin/riscv-none-elf-nm.exe'
$env:PYTHONIOENCODING = 'utf-8'
Push-Location $root
try {
    if (!$SkipGowin) {
        & python sw/socgen/socgen.py fw/boards/mpm_can/mpm_can.gwsoc --build --toolchain gowin
        if ($LASTEXITCODE) {throw 'Gowin build failed'}
    }
    $header = Get-Content -LiteralPath 'fw/boards/mpm_can/soc.h' -Raw
    if ($header -notmatch '(?m)^#define\s+SYSCLK_HZ\s+60000000[Uu]?\s*$') {
        throw 'CAN smoke: expected a 60 MHz SoC clock'
    }
    $src = 'fw/Core/Src/can.c','fw/Core/Src/plic.c','fw/Core/Startup/start.S','fw/boards/mpm_can/smoke.c'
    & $gcc -DASKORV_MPM_CAN_SMOKE=1 -march=rv32im_zicsr -mabi=ilp32 -std=c17 -Os -g -nostdlib -ffreestanding -fno-builtin -ffunction-sections -fdata-sections '-Wl,--gc-sections' '-Tfw/GW1NR9.lds' -Ifw/Core/Inc -Ifw/boards/mpm_can @src -o hw/boards/mpm_can/impl/can_smoke.elf
    if ($LASTEXITCODE) {throw 'RISC-V link failed'}
    & $nm -n hw/boards/mpm_can/impl/can_smoke.elf | Select-String 'can_smoke_'
    & $objcopy -O binary hw/boards/mpm_can/impl/can_smoke.elf hw/boards/mpm_can/impl/can_smoke.bin
    if ($LASTEXITCODE) {throw 'RISC-V objcopy failed'}
    $pnr = 'hw/boards/mpm_can/impl/pnr'
    if (!$SkipGowin) {
        $report = (Get-Content -LiteralPath "$pnr/riscv_tr_content.html" -Raw) -replace '<[^>]+>', ' '
        $clock = [regex]::Match($report, 'clk_core\s+([0-9.]+)\(MHz\)\s+([0-9.]+)\(MHz\)')
        $setup = [regex]::Match($report, 'clk_core\s+Setup\s+(-?[0-9.]+)\s+([0-9]+)')
        $hold = [regex]::Match($report, 'clk_core\s+Hold\s+(-?[0-9.]+)\s+([0-9]+)')
        if (!$clock.Success -or !$setup.Success -or !$hold.Success) { throw 'CAN smoke: missing timing evidence' }
        $target = [double]::Parse($clock.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
        $fmax = [double]::Parse($clock.Groups[2].Value, [Globalization.CultureInfo]::InvariantCulture)
        if ($target -lt 60 -or $fmax -lt $target -or [int]$setup.Groups[2].Value -ne 0 -or [int]$hold.Groups[2].Value -ne 0) {
            throw 'CAN smoke: timing not verified at 60 MHz'
        }
        & python sw/mergetool/mergetool.py hw/boards/mpm_can/impl/can_smoke.bin "$pnr/riscv.posp" "$pnr/riscv.fs" hw/boards/mpm_can/impl/can_smoke.fs
        if ($LASTEXITCODE) {throw 'Bitstream merge failed'}
        Get-FileHash hw/boards/mpm_can/impl/can_smoke.fs
    }
} finally {Pop-Location}
