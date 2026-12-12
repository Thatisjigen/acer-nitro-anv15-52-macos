# Licenses and redistribution

The rule of this repository: **no Apple binary and no third-party package unless it was verified that it can be redistributed.** In practice there is no binary of anyone else here: everything is downloaded from fixed URLs, with its hash, on the machine of whoever installs.

## What is in the repository

| File | License | Notes |
| --- | --- | --- |
| Scripts, documents, `efi/kexts/UTBMap-ANV.kext`, `efi/kexts/EHD0Off-ANV.kext`, `efi/kexts/USBPorts.kext`, the `*-ANV` SSDTs, `postinstall/overrides/` | MIT ([LICENSE](../LICENSE)) | Written for this project. `SSDT-PLUG-ANV`, `SSDT-EC-USBX-ANV` and `SSDT-AWAC-ANV` follow the samples of OpenCore |
| `efi/kexts/NMLibVal.kext` | BSD-3-Clause | Written for this laptop, a Lilu plugin built with Lilu's SDK (BSD-3-Clause). Only the compiled kext is here; its source is in a private repository for now |
| `efi/config.template.plist`, `efi/config.install.template.plist` | BSD-3-Clause ([text](../efi/licenses/OpenCore-BSD-3-Clause.txt)) | They derive from OpenCore's `Sample.plist` |
| `efi/kexts/XHCI-unsupported.kext/Contents/Info.plist` | GPL-2.0 ([text](../efi/licenses/GPL-2.0.txt)) | By RehabMan, with more IDs than in his repository; only an `Info.plist` |
| `efi/acpi/SSDT-NITRO.*` | GPL-3.0 | From ptnzzn's fork of NitroSense-macOS |
| `efi/acpi/SSDT-DEEPIDLE.*` | BSD-3-Clause ([text](../efi/licenses/S0ixStandby-BSD-3-Clause.txt)) | From [labrouss's S0ixStandby](https://github.com/labrouss/S0ixStandby): the source as it is, compiled with `iasl` 20260930 |
| `efi/acpi/SSDT-PWRB-QE0.*`, `efi/acpi/SSDT-PWRB-HIDL.*`, `efi/acpi/SSDT-FIXSHUTDOWN-WOL-ANV.*` | MIT ([LICENSE](../LICENSE)) | Written for this project |
| `postinstall/S5LanWake/` | MIT ([LICENSE](../LICENSE)) | Written for this project: Lilu plugin source for S5 GPE `0x42` Wake on LAN, compiled on your machine against Lilu's SDK (BSD-3-Clause) |
| `efi/acpi/SSDT-USB-Reset.*` | Not stated | Copied from the EFI of NullMoth's 1401 app: 110 bytes, one condition on `_STA`. To be redone separately if the author asks |
| `postinstall/drop_flat_weak_binds.py`, `blendtest.m`, `nvk-requirements.txt` | MIT | Written for this project |

## What is downloaded

URLs and hashes are in [efi/sources.lock.json](../efi/sources.lock.json) and [postinstall/manifest.json](../postinstall/manifest.json).

| Component | License | How this repository treats it |
| --- | --- | --- |
| OpenCore, Lilu, VirtualSMC, WhateverGreen, RestrictEvents, BrightnessKeys | BSD-3-Clause | Downloaded from their releases. Lilu: 1.7.3 for the `install` profile, and the 1.7.2 DEBUG release only for its SDK, which the Lilu plugins are compiled against, and for the bundle that the Lilu compiled from the fork goes into |
| VoodooI2C | GPL-3.0 | Downloaded |
| itlwm, AirportItlwm | GPL-3.0 | Downloaded |
| BlueToolFixup (BrcmPatchRAM) | GPL-2.0 | Downloaded |
| NVMeFix, VoodooPS2, RealtekRTL8111, CpuTopologyRebuild, SimpleHDA, USBToolBox, IntelBluetoothFirmware, AMFIPass | See each project | Downloaded |
| `HfsPlus.efi`, `apfs_aligned.efi` | Apple binaries | Downloaded from acidanthera/OcBinaryData, never copied here |
| WhateverXe Graphics 0.4.4 | Tools BSD-2-Clause, payloads excluded | **Modified Apple drivers:** downloaded from b00t0x's release and installed as they are |
| NullMoth 3.0 | PolyForm Noncommercial 1.0.0; Mesa; NVIDIA firmware with its own license | Downloaded from the release. **Noncommercial use** |
| NVIDIA Linux driver 620.70.06 (`.run`) | NVIDIA's driver licence | Downloaded from NVIDIA; NullMoth's installer keeps only the four GSP firmware files of it, in `/Library/NullMoth/nvfw`. Never published here |
| NVIDIA DLSS SDK 310.9.16 runtimes, NGX 620.70.06, nvJitLink 12.9.86 | NVIDIA DLSS SDK licence, NVIDIA driver licence, CUDA EULA | Downloaded by NullMoth's `dlss_fetch.sh` on your Mac during `install`, each checked against a pinned SHA-256, into `/Library/NullMoth/dlss` with the GPU kernels built from them. Never published here; do not publish that folder |
| Sound Open Firmware firmware | Intel license | Downloaded, embedded in the kext on your machine. Do not publish that kext without reading `LICENCE.Intel` |
| open-gpu-kernel-modules | MIT and GPL-2.0 | Downloaded to compile NVRM, and its 610.57.04 headers for NVK |
| Four commits of Mesa `main` for NAK (`postinstall/nvk-mesa/`) | MIT | The patches as Mesa published them, with their authors, Axel Gneiting and Mel Henning; applied by the `nvk` stage after the fork's chain |
| Mesa 26.3.0-rc3 (`90a959eb`) | MIT for NVK, the rest as each file says | Downloaded to compile NVK with the patches of the NVIDIA fork. NAK's Rust crates come from crates.io through Mesa's `.wrap` files; the fork lists their licences in `licenses/nvk-rust-crates.txt` |
| LLVM and clang 22.1.8, SPIRV-LLVM-Translator 22.1.7 | Apache-2.0 with LLVM exceptions | Sources downloaded and compiled on your machine, only to build NVK |
| glslang, SPIRV-Tools, SPIRV-Headers | BSD-3-Clause, Apache-2.0, MIT | Sources downloaded and compiled on your machine, only to build NVK |
| Python 3.12 (python-build-standalone), meson, ninja, mako, MarkupSafe, PyYAML, packaging, cmake, pkgconf | PSF, Apache-2.0, MIT, BSD | Downloaded with their hashes into a folder of the build, only to build NVK |
| Rust 1.97.1, bindgen, cbindgen | MIT or Apache-2.0; cbindgen MPL-2.0 | Installed by rustup and cargo into the build folder, only to build NVK |
| SimpleMtkBtFw release 1.1.0 | GPL-3.0 | Downloaded only for the `Info.plist` of the loader and of the patcher, which are both compiled from the fork; one USB match is added to the loader's |
| MT7920 firmware, from linux-firmware | MediaTek's licence (`LICENCE.mediatek`) | Downloaded with its hash and built into AirportMtkWlan on your machine. It may be redistributed with MediaTek chips, but not under the GPL: **do not publish the compiled kext** |

## What is compiled from the forks

| Fork | License | What it means |
| --- | --- | --- |
| nvidia-macos-driver | PolyForm Noncommercial 1.0.0; translator LGPL-3.0 | **The compiled kexts, plugin and NVK are for noncommercial use only:** NVK is Mesa's MIT code with the fork's patches. The branch also holds 25 commits by kitsuneislife from [nmx-intel](https://github.com/kitsuneislife/nmx-intel), 4 in the NVAccel compiled here and 21 in NMIntelFB, which is not installed here. That project states no license: the author agreed to their use, with nothing in writing |
| NvGfx (`darwin.mk`, to compile NVIDIA's RM and NVKMS for macOS) | PolyForm Noncommercial 1.0.0 | Not redistributed |
| HybridPM | Thou Shalt Not Profit 1.0 | XE-PM code by JulioNectar: non-profit use, same license |
| WhateverXe, AppleALC, Lilu, S0ixStandby | BSD-3-Clause | Lilu: acidanthera's 1.7.2 and one commit. S0ixStandby: labrouss's 0.6.7 and three commits ([text](../efi/licenses/S0ixStandby-BSD-3-Clause.txt)) |
| SimpleMtkWlan | GPL-2.0 | Without its firmware, which is generated at build |
| RTL8111_driver_for_OS_X | GPL-2.0 | Mieze's 2.4.2 and one commit for S5 Wake on LAN and PME state |
| SimpleMtkBtFw (the loader and the patcher) | GPL-3.0 | |
| LatSOF-Audio, nvenc, SMCNvidiaGPU | MIT | |
| IntelHybridCores | MIT | By rodgod-rr (Rodrigo Lacerda Rangel Santos): his `main`, unchanged |
| ForbiddenItlwm | GPL-3.0 for BTLEAdvFixup, the only part compiled | |
| NitroSense-macOS | GPL-3.0 | |
| USBKeeper (USBDiskKeeper) | None stated yet | Not a fork: written for this laptop, in its own repository, which has no license file yet. Compiled on your machine, not redistributed |

**macOS** belongs to Apple, and its license says it runs on Apple hardware. This repository does not contain macOS: the recovery is downloaded from Apple. Decide what you are allowed to do.

Licenses were checked on 3 November 2026, Lilu's and IntelHybridCores' on 17 November 2026; where it says "see each project" they were not read one by one, because nothing of those projects is redistributed here.
