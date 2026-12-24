# EFI

Two profiles, built by `efi/build_efi.py` in `build/EFI/EFI/`:

| Profile | Folder | What for | Compile? |
| --- | --- | --- | --- |
| `install` | `OC-INSTALL` | Install macOS, recovery. The config that installed macOS on the test machine | No, downloads only |
| `full` | `OC` | The system with the drivers | Yes: seventeen kexts, from the forks, USBKeeper and in-repo `S5LanWake` |

Neither has `EFI/BOOT/BOOTx64.efi`, and `LauncherOption` is `Disabled`: rEFInd stays the main boot manager and OpenCore is one of its entries ([refind-opencore.conf](refind-opencore.conf)). Linux and Windows start from their own rEFInd entries, without going through OpenCore.

**There are no third-party or Apple binaries here:** the one compiled kext in this folder is NMLibVal, written for this laptop and checked by its hash like the rest. The builder downloads the others from fixed URLs and checks the hash of each archive, each executable and each `Info.plist` ([sources.lock.json](sources.lock.json)). A difference stops everything.

## Identity: your values

`config.template.plist` and `config.install.template.plist` hold OpenCore's sample values instead of serial, MLB, SystemUUID and ROM. Yours are generated once:

```bash
python3 efi/build_efi.py identity
```

They are in `private/identity.json`, readable only by you and outside Git. The serial comes from OpenCore's `macserial` for MacBookPro16,2, the UUID is random, the ROM is 6 random bytes marked as a local address. **Do not regenerate them at each update:** macOS would see another Mac. Do not publish `private/`, an EFI built with your identity, or OpenCore's logs, which can hold these values. `build/` is outside Git for the same reason.

Want your own values? Write `private/identity.json` with the keys `SystemSerialNumber`, `MLB`, `SystemUUID`, `ROM` (hexadecimal). Apple services were not tested.

## What is specific to this Acer

| What | File | What for |
| --- | --- | --- |
| Processors | `acpi/SSDT-PLUG-ANV` | 20 `Processor` objects with the UIDs read from the MADT of this PC |
| EC and USB | `acpi/SSDT-EC-USBX-ANV` | A fake EC for macOS; the real EC0 stays |
| Clock | `acpi/SSDT-AWAC-ANV` | Legacy RTC, only with Darwin |
| `_OSI` | `acpi/SSDT-XOSI-ANV` and an ACPI patch | `XOSI` emulates Windows under Darwin and falls through to native `_OSI` on other OSes; `TableLength` is `0` so BIOS options that change the DSDT length (such as Wake on LAN) do not skip the patch |
| USB | `acpi/SSDT-USB-Reset`, `kexts/UTBMap-ANV.kext` | A map with the 9 real ports and their type |
| Brightness | `acpi/SSDT-PNLF-ANV` | PNLF with UID 19 for WhateverXe |
| NitroSense EC | `acpi/SSDT-NITRO` | EC window `0xFE708500`, only with Darwin |
| Sleep | `acpi/SSDT-DEEPIDLE` | Offers macOS Deep Idle, `\_SB.LPS0` and `\_GPE.LXEN`, only with Darwin: macOS sleeps in S0. In S3 this board wakes by itself through its USB controller after a few seconds. From [labrouss's S0ixStandby](https://github.com/labrouss/S0ixStandby), as it is |
| Power button | `acpi/SSDT-PWRB-QE0`, `acpi/SSDT-PWRB-HIDL` and an ACPI patch | The EC reports a press as query `_QE0`, which the firmware hands only to Windows' HID driver and only while EC RAM bit `EC0.HIDL` (`0x61` bit 0) is set. Under Darwin `SSDT-PWRB-HIDL` sets `EC0.HIDL = 1` in `PWRB._INI`, and `SSDT-PWRB-QE0` notifies `PWRB` on `_QE0` (falling through to `XQE0` on other OSes) and gives it the EC's wake GPE `0x6E` (the patch renames `_QE0` to `XQE0` in the `ACRPRDCT` DSDT with `TableLength = 0`). Together they give a full wake from Deep Idle via the power button; while awake the EC does not send `_QE0` |
| Shutdown & Wake on LAN | `acpi/SSDT-FIXSHUTDOWN-WOL-ANV` and an ACPI patch | Renames `_PTS(1)` to `ZPTS(1)` in the `ACRPRDCT` DSDT (`TableLength = 0`). Always calls `ZPTS(Arg0)`, then under Darwin on S5 (`Arg0 == 5`) disarms non-LAN PME wake sources (`XHCI`, `TXHC`, `XDCI`, `HDAS`, `CNVW`, `TDM0`, `TDM1`, `RP05`) so macOS shuts down cleanly with BIOS Wake on LAN enabled, and arms `RP07` (Realtek `10EC:2600`) + GPE `0x42`. Paired with `S5LanWake.kext` and the `RealtekRTL8111` fork |
| RTX power | `acpi/SSDT-PEGP-PINS-ANV` | Off in the config. The firmware fills the RTX's reset and power pads with statements macOS skips; this table repeats them, only with Darwin. `nvrtd3=2` needs it, and on its own it switches nothing ([README](../README.md#rtx-power-off)) |
| Duplicate table | `ACPI/Delete` in the config | Removes one of the two 101-byte `ACRPRDCT` SSDTs: otherwise `AE_ALREADY_EXISTS` on AEVD |
| Memory | `Booter/MmioWhitelist` | Keeps the MMIO at `0xFF000000`: without it, a page fault at boot |
| Trackpad | `Kernel/Patch` | VoodooI2C waits for VoodooGPIO without a limit instead of 1 s. Valid only for this binary of VoodooI2C |
| CPU | `Kernel/Emulate`, `Kernel/Patch` | Comet Lake CPUID, hyper-threading, `ProvideCurrentCpuInfo` |
| Panel | `DeviceProperties` on `Pci(0x2,0x0)` | EDID of the CSOT MNF601BA3-1 with the 180 Hz mode, stolen memory at 60 MB. WhateverXe also reads the bits from it: keep it, see [below](#if-your-panel-is-different) |
| Audio | `DeviceProperties` on `Pci(0x1F,0x3)` | `layout-id` 67 |
| Model | `PlatformInfo` | MacBookPro16,2: with 16,1 `displaypolicyd` waits for a MUX and USB-C does not light up |

SMBIOS uses `UpdateSMBIOSMode=Custom` with `CustomSMBIOSGuid=true`, to stay within macOS. The SSDTs are injected only from this OpenCore entry. The processors' SSDT creates its objects outside `If (_OSI("Darwin"))`, because macOS did not start otherwise; `_STA` stays conditional.

`SSDT-USB-Reset` comes from the EFI of NullMoth's 1401 app and is 110 bytes: its source here comes from `iasl -d`. The other `.aml` files are the ones that ran, byte for byte, with the source next to them. To recompile them you need `iasl`: the header changes with the version, the content does not. The builder uses the `.aml` files of the repository.

## If your panel is different

The EDID in `DeviceProperties` (`AAPL00,override-no-connect`) is the one of the CSOT panel, with the 180 Hz mode rebuilt. Without the right EDID the panel may stay dark or run at another rate. Another panel needs it removed or redone, and that was never tried.

**That EDID also sets the colour depth.** WhateverXe reads the bits from it before WindowServer asks for the modes. It counts only if it is 128 bytes with the right checksum, EDID 1.4, DisplayPort interface; byte 20 here is `a5`, 8 bits. That keeps the panel at 24 bits, which is what removed the red and burnt colours at wake. If you remove the override, or your EDID says 10 bits or breaks those conditions, the panel can go to 30 bits and those colours can come back. This is deduced from what was seen here, not tested on another panel.

## Kexts

| Group | Kexts |
| --- | --- |
| Base | Lilu (1.7.3, compiled from the fork: see below), RestrictEvents, IntelHybridCores (the scheduler and `hw.perflevel` know P-cores from E-cores; `hcmode=4`), HybridPM (on unless `-nohpm`; the cores choose their own clock unless `hpmauto=0`; EPP 64, `hpmepp=N` for another), NVMeFix (1.1.4 `de71dd7`), NMLibVal (with AMFI on, the GPU drivers in `/Library/GPUBundles` load: see the [README](../README.md#amfi)) |
| Graphics | WhateverXe (0.9.0, in place of WhateverGreen), BrightnessKeys |
| Audio | AppleALC, SimpleHDA (1.0.3), NMHDA (HDMI audio of the RTX; volume and mute of the displays with `nmhdavol=1`), IDispHDA (the Iris Xe over USB-C) |
| SMC | VirtualSMC, SMCBatteryManager, SMCNvidiaGPU (2.6) |
| Input | VoodooI2C with its plugins, VoodooI2CHID, VoodooPS2Controller with its keyboard plugin |
| USB | USBToolBox, UTBMap-ANV, XHCI-unsupported, USBDiskKeeper (the USB stick OpenCore starts from stays attached when its port drops it at wake) |
| Network | RealtekRTL8111 (fork branch `acer/current`: S5 Magic Packet Wake on LAN, clean PME_Status, D0/PLL/PHY restore after `disable()`, warm-reboot `wolCapable`), S5LanWake (in-repo Lilu plugin: re-enables GPE `0x42` and clears `PCIEXP_WAKE_DIS` on S5 power-off; `-s5woloff` turns it off), AirportMtkWlan, SimpleMtkBtFw, SimpleMtkBtPatcher, BTLEAdvFixup, BlueToolFixup: the original MediaTek MT7920. AirportMtkWlan and BTLEAdvFixup give it AirDrop on by default. SimpleMtkBtFw gets one more USB match, `13D3:3622`, the Bluetooth of this laptop. SimpleMtkBtPatcher is compiled from the fork: it touches only the transfers of the MediaTek controller, and prepares USB buffers read only, without the backtraces the release logs for every USB transfer |
| Laptop | NitroEC, S0ixStandby (labrouss's 0.10.23, fork branch `acer/current`: Deep Idle `_DSM` calls, HPET comparator fix, and Alder/Raptor Lake defaults for `s0ixfn=0x198`, Wi-Fi D3, HDA clock/power gating and leaving the iGPU untouched) |

**Lilu comes from the fork,** which is acidanthera's 1.7.3 with one commit: 16 KiB for the plugins' trampolines instead of 4. The kexts of this EFI took 4077 of the 4096 bytes, and a route that finds no room fails while Lilu still reports success: with the 60 bytes of IntelHybridCores, IDispHDA lost its last three routes and the DisplayPort audio of the Iris Xe was gone. With 16 KiB the kexts here take 4176 bytes and every route is there. `build` compiles it and puts it in the bundle of acidanthera's release; it is the same file as on the test machine.

**IntelHybridCores (0.5.1), by rodgod-rr, takes the place of CpuTopologyRebuild,** which stays in the EFI, disabled: the two do not go together. It resolves kernel offsets from instruction signatures, includes the early-boot route race fix and mode 4 starvation guard, and runs on 26.7.5 (25G450) with `hcmode=4`. `sysctl debug.hc_selftest debug.hc_mode` reports its status.

Present and disabled: CpuTopologyRebuild, UTBDefault, EHD0Off-ANV, USBPorts, WhateverGreen, itlwm, and AirportItlwm, IntelBluetoothFirmware and IntelBTPatcher. **With an Intel card** in place of the MT7920, enable those three and disable AirportMtkWlan, SimpleMtkBtFw and SimpleMtkBtPatcher: that was tested with an AC 8265. Disable BTLEAdvFixup too: it is for the MediaTek card, and was not tried with the Intel one.

Also present and disabled, because at boot they find nothing on this laptop: SMCLightSensor (no light sensor), SMCProcessor (no processor it supports), SMCSuperIO (no SuperIO chip), VoodooPS2Mouse and VoodooPS2Trackpad (the trackpad is on I2C).

## Boot-args of the `full` profile

| Boot-arg | Whose | What for |
| --- | --- | --- |
| `keepsyms=1` | macOS, SimpleHDA | Symbols in panics. SimpleHDA links Apple's audio driver against them: **without it there is no sound** |
| `ipc_control_port_options=0` | NullMoth | Turns off the kernel's pinned and immovable task control ports, as NullMoth asks. AMFI stays on: there is no `amfi` boot-arg, NMLibVal lets the GPU drivers load |
| `-allow3d -disablegfxfirmware` | WhateverXe | Intel acceleration |
| `-wex-nv-video` | WhateverXe | Safari's GPU process may map the NVIDIA runtime's decoders, so Safari decodes H.264, HEVC and VP9 on the RTX. The other processes need no boot-arg for that |
| `hcmode=4` | IntelHybridCores | Background work on the E-cores only. Its own default is mode 2, which only prefers them; `-hcoff` turns the kext off |
| `shda-lang=it` | SimpleHDA | The language of the audio outputs' names, Italian here: put your own. Without it SimpleHDA reads `prev-lang:kbd` from NVRAM, which the emulated NVRAM does not have, and on the test machine it fell back to Chinese |
| `nmhdavol=1` | NMHDA | Volume and mute in macOS for the audio of every display: HDMI on the RTX, DisplayPort over USB-C. Tested here: the slider and mute change the level. At 100 the samples are untouched |
| `nvrmaspm=1` | NVRM | Asks for PCIe ASPM L1 on the RTX's link. Nothing changes here: the port above the RTX offers no ASPM |
| `nvrmfbddc=1` | NVRMFB | A DDC/CI bus for each monitor on the RTX, for monitor-control apps. Tested here: the brightness read from the monitor |
| `nvfb10bit=1 nvfbhdr=1` | NVRMFB | HDR10 on the RTX's HDMI, for a monitor whose EDID lists PQ: in RGB, at 10 bits where the HDMI clock allows it and at 8 bits with the PQ curve above that. 10-bit output alone showed no change here |
| `nvfbkeepfront=1` | NVRMFB | The frame stays on screen across a mode change. Not judged yet |
| `nvfbvrr=1` | NVRMFB | Variable refresh, when the monitor offers it. Not testable here: the monitor gives no VRR range over HDMI |

On in the kexts themselves, each with a boot-arg that turns it off: the framebuffer, accelerator and four heads of the RTX, its 30-bit desktop (`nvfb30=0`) and HDR10 in RGB (`nvfbhdr422=1` keeps the YCbCr 4:2:2 fallback, `nvfbhdrbt2020=1` declares BT.2020 again); in WhateverXe the recovery from GPU hangs (`-wex-no-reset-recover`, and for the parts taken from other forks `-wex-no-ccs-restore`, `-wex-no-reset-notify`, `-wex-no-reset-skip`), Intel's workaround Wa_18022495364 (`-wex-no-adln-ctx-invalidate`), the guard on the display interrupts around a display sleep (`-wex-no-display-sleep-irq`), Metal compute on the render engine (`-wex-parallel-compute` gives the second engine back), the render engine's workarounds (`-wex-no-engine-wa`, `-wex-no-aux-inv`), Intel's plug-in for Metal Performance Shaders switched off (`-wex-intel-mps-plugin` leaves it on), the 64 KB class of thread-group memory (`-wex-no-slm-64k`), the GT forcewake balanced after a hang report (`-wex-tgl-no-hangwake`), the idle status buffer kept across a wake from S0 (`-wex-no-s0-csb-resync`) and the panic when the GPU stays hung for 10 of 15 minutes (`-wex-no-gpu-panic`), coherent scanout and the larger display buffer that scaled modes need (`-wex-no-scanout-coherent`, `-wex-no-hidpi-dbuf`), the HDR switch for a monitor on USB-C (`-wex-no-hdr-modes`, `-wex-no-hdr-sgx`); HybridPM's turbo (`-nohpm`), autonomous clock (`hpmauto=0`) and D3hot for driverless PCI devices (`hpmd3=0`); Wi-Fi 6 on the MT7920 (`-mtknohe`), AWDL and Bluetooth LE advertising for AirDrop (`-mtkawdloff`), and its PCIe link kept out of ASPM (`-mtkallowaspm`); in S0ixStandby (`-s0ixoff` turns it off) the Alder/Raptor Lake defaults: `_DSM` filter `0x198` (`s0ixfn=0xffffffff` runs every function), iGPU untouched (`-s0ixgpureset` / `-s0ixgpuprobe`), Wi-Fi D3 for sleep and HDA clock/power gating (`CGCTL` mask `0x003F01FF`, `PGCTL` 0).

Off by default, with a boot-arg that turns it on: `nvrtd3=2`, the RTX's power-off when it is idle, which also needs `SSDT-PEGP-PINS-ANV` enabled ([README](../README.md#rtx-power-off)).

## Picker and quirks of the `full` profile

The picker starts the default entry after 5 seconds (`Timeout`), shows the recovery and the NVRAM reset only after Space (`HideAuxiliary`), and looks only at APFS volumes on NVMe and USB disks (`ScanPolicy` `0x280103`). The `install` profile keeps its own values: it waits for you, and it sees the recovery on the stick.

`PowerTimeoutKernelPanic` is off. With the quirk on, the test machine had `net.filter_state` at `pf` and `enable_netagent` at 0, and AirDrop did not use Skywalk channels, as ForbiddenItlwm's PR #59 describes; with it off `enable_netagent` is 1 and `sharingd` uses channel flows as well. Without the quirk a driver that is too slow at a power change panics the system, as on a Mac: one sleep of 50 s was clean that way.

## NVRAM of the `full` profile

The `full` profile emulates NVRAM in memory, as the entry in use on the test machine: `UEFI` › `Drivers` loads `apfs_aligned.efi`, `HfsPlus.efi`, then `OpenVariableRuntimeDxe.efi` and `OpenRuntime.efi`, both with `LoadEarly`, as Configuration.pdf 11.11 asks, then `ResetNvramEntry.efi`. `OpenVariableRuntimeDxe.efi` comes from the same OpenCore 1.0.9 archive. `WriteFlash`, `LegacySchema`, `NVRAM` › `Add` and `Delete` and the boot-args are as before. Nothing macOS or the kexts write reaches the firmware's flash. OpenCore makes an empty `NVRAM` folder on the stick; nothing is saved there.

Lost at each restart: panic reports, the variables macOS writes (the volume of the startup sound, `sudo nvram` changes) and the count of NullMoth's boot guard, which so never trips. macOS updates need the real NVRAM. How to go back to it, and what was not tried yet: [README](../README.md#nvram). The `install` profile keeps the real NVRAM and does not get this driver.

## Differences from the tested EFIs

**`install` profile:** all 71 assembled files are identical to the ones that installed macOS on the test machine. The only difference in `config.plist` is the identity. `Tools/` and `Resources/` are absent, as the `Builtin` picker does not use them. It keeps the MacBookPro16,1 model of that install, with a serial generated for 16,2: on the test machine the move from 16,1 to 16,2 happened on a system already installed.

**`full` profile:** the comparison is in `tools/sanitize_config.py compare`. In `config.plist` only these change:

- the identity;
- 15 keys an editor had dropped, put back with the value OpenCore 1.0.9 uses when they are absent, so that `ocvalidate` passes: same behaviour. Among them `FixupAppleEfiImages`, `false` because that is what its absence meant in the tests. `InitialMode` is `Auto`: an empty one is illegal for `ocvalidate`;
- NMAppFree and AMFIPass, disabled in the tested EFI, left out: with AMFI on, NMLibVal takes their place;
- `SSDT-PEGP-PINS-ANV`, published off, is not in the tested EFI: it is the table of the RTX's power-off, see above;
- the comments, the driver's in English.

Among the binaries, everything downloaded matches the test machine byte for byte, except:

| File | Difference |
| --- | --- |
| `AirportItlwm` | Tested: build `738d4c6`. Downloaded: `7204c69`, because the `v2.4.0-alpha` release was published again and the old build is gone. **Not tested** |
| `Lilu`, `WhateverXe`, `IntelHybridCores`, `AppleALC`, `NMHDA`, `SMCNvidiaGPU`, `HybridPM`, `NitroEC`, `IDispHDA`, `AirportMtkWlan`, `SimpleMtkBtPatcher`, `SimpleMtkBtFw`, `BTLEAdvFixup`, `USBDiskKeeper`, `S0ixStandby`, `RealtekRTL8111`, `S5LanWake` | Compiled by you, in release, from the latest commit of the forks, USBKeeper and `postinstall/S5LanWake`: see [postinstall/README.md](../postinstall/README.md). `S0ixStandby` reproduces the tested binary byte for byte with the same Command Line Tools; the others may differ in UUID, debug map or version string as that page says. `AirportMtkWlan` holds MediaTek's firmware: do not publish it |
| `NMLibVal` | None: the kext that ran, from this repository |
| `UTBMap-ANV`, `EHD0Off-ANV`, `AppleALC`, `HybridPM` | Only comment strings in their `Info.plist` |

The tested folder also has `Tools/` and `Resources/`, which the `Builtin` picker does not use, an older config and four text notes. Nothing else differs.

## Validate

```bash
python3 efi/build_efi.py validate build/EFI/EFI/OC
```

It runs `ocvalidate` 1.0.9, then checks that each file named in the config exists and that each kext comes after those it depends on. `ocvalidate` says the config is well written, not that the PC boots.

## Write to the USB stick

```bash
python3 efi/build_efi.py deploy --profile full --volume /Volumes/OPENCORE
```

It validates the folder first, as above, and stops if it does not pass. Without `--go` it writes nothing. With `--go` it saves the folder it replaces in `private/efi-backups/`, copies next to it, reads back, compares, and only then swaps the two folders. It does not touch `EFI/BOOT`, other folders, BootOrder, NVRAM or rEFInd, and accepts only a writable FAT volume.
