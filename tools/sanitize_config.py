#!/usr/bin/env python3
"""Turn a working OpenCore config.plist into a template that can be published.

  python3 tools/sanitize_config.py make SOURCE TEMPLATE     write the template: identity replaced by OpenCore's sample values,
                                                            missing OpenCore 1.0.9 keys added with the value OpenCore uses
                                                            when they are absent, comments brought up to date
  python3 tools/sanitize_config.py compare SOURCE TEMPLATE  print what differs; identity values are never printed

Exit code of compare: 0 when the only differences are the identity and the expected ones, 1 otherwise. Comment fields do not count:
OpenCore does not read them.
"""
import plistlib
import re
import sys

IDENTITY_KEYS = ('SystemSerialNumber', 'MLB', 'SystemUUID', 'ROM')
PLACEHOLDERS = {'SystemSerialNumber': 'W00000000001', 'MLB': 'M0000000000000001',
                'SystemUUID': '00000000-0000-0000-0000-000000000000', 'ROM': bytes.fromhex('112233445566')}

# A config re-saved by an older editor loses these keys and ocvalidate 1.0.9 reports them. Each value is the default of
# OcConfigurationLib.h at OpenCore 78d5ff8, so adding it changes nothing OpenCore does. InitialMode is the one exception to "the
# default": its default is the empty string, which ocvalidate refuses, and "Auto" is the only mode that does not force one.
MISSING_DEFAULTS = {
    ('Booter', 'Quirks', 'ClearTaskSwitchBit'): False,
    ('Booter', 'Quirks', 'FixupAppleEfiImages'): False,
    ('Kernel', 'Quirks', 'DisableIoMapperMapping'): False,
    ('Misc', 'Boot', 'InstanceIdentifier'): '',
    ('UEFI', 'Output', 'ConsoleFont'): '',
    ('UEFI', 'Output', 'GopBurstMode'): False,
    ('UEFI', 'Output', 'InitialMode'): 'Auto',
    ('UEFI', 'ProtocolOverrides', 'PciIo'): False,
    ('UEFI', 'Quirks', 'ResizeUsePciRbIo'): False,
    ('UEFI', 'Quirks', 'ShimRetainProtocol'): False,
    ('UEFI', 'Unload'): [],
}

# OpenCore does not read comments: these say what each kext is here.
KEXT_COMMENTS = {
    'Lilu.kext': 'Lilu 1.7.2, fork branch acer/current: 16 KiB for the trampolines of its plugins instead of 4, which the kexts here fill',
    'NMLibVal.kext': 'NMLibVal: with AMFI on, the processes that load the GPU drivers in /Library/GPUBundles accept them, chosen by path; needs Lilu',
    'AppleALC.kext': 'AppleALC 1.9.8 with ALC245 layouts 66 and 67, fork branch acer/current',
    'NMHDA.kext': 'NMHDA of NullMoth, fork branch acer/current: HDMI audio of the RTX, 10DE:22EC; nmhdavol=1 gives the audio of the displays volume and mute',
    'CpuTopologyRebuild.kext': 'CpuTopologyRebuild 2.0.2: off, IntelHybridCores takes its place and the two do not go together',
    'IntelHybridCores.kext': 'IntelHybridCores 0.1.0 of rodgod-rr, in place of CpuTopologyRebuild: background work on the E-cores (hcmode=4), hw.perflevel; needs Lilu',
    'SMCLightSensor.kext': 'VirtualSMC 1.3.9: off, it finds no light sensor on this laptop',
    'SMCProcessor.kext': 'VirtualSMC 1.3.9: off, it finds no processor it supports on this laptop',
    'SMCSuperIO.kext': 'VirtualSMC 1.3.9: off, it finds no SuperIO chip on this laptop',
    'VoodooPS2Controller.kext/Contents/PlugIns/VoodooPS2Mouse.kext': 'VoodooPS2 2.3.8: off, the trackpad is on I2C',
    'VoodooPS2Controller.kext/Contents/PlugIns/VoodooPS2Trackpad.kext': 'VoodooPS2 2.3.8: off, the trackpad is on I2C',
    'SMCNvidiaGPU.kext': 'RTX sensors for VirtualSMC, fork branch acer/current; built together with NVRM',
    'WhateverXe.kext': 'WhateverXe 0.8.7, fork branch acer/current; in place of WhateverGreen',
    'HybridPM.kext': 'XE-PM (JulioNectar, TSNPL 1.0) as a Lilu plugin; on by default, -nohpm turns it off; autonomous HWP on by default, hpmauto=0 turns it off; EPP 64, hpmepp=N for another; driverless PCI D3hot on by default, hpmd3=0 turns it off',
    'NitroEC.kext': 'NitroEC, fork branch acer/current: EC window 0xFE708500; puts the fans back to Auto when nitrod stops answering',
    'AirportItlwm.kext': 'AirportItlwm 2.4.0-alpha laobamac: only for an Intel card, in place of the MT7920',
    'IntelBluetoothFirmware.kext': 'Intel Bluetooth 2.5.2 lshbluesky: only for an Intel card',
    'IntelBTPatcher.kext': 'Intel Bluetooth 2.5.2 lshbluesky: only for an Intel card',
    'BlueToolFixup.kext': 'BrcmPatchRAM 2.7.2: for the Bluetooth of either card',
    'AirportMtkWlan.kext': 'AirportMtkWlan of SimpleMtkWlan, fork branch acer/current: the original MT7920 Wi-Fi card, Wi-Fi 6 unless -mtknohe, AWDL for AirDrop on by default, firmware generated at build',
    'BTLEAdvFixup.kext': 'BTLEAdvFixup of ForbiddenItlwm, fork branch acer/current: Bluetooth LE advertising for AirDrop on the MT7920, on by default (-mtkawdloff turns it off); needs Lilu',
    'SimpleMtkBtFw.kext': 'SimpleMtkBtFw 1.1.0 with the USB match 13D3:3622 of this laptop: Bluetooth of the MT7920',
    'SimpleMtkBtPatcher.kext': 'SimpleMtkBtPatcher, fork branch acer/current: Bluetooth of the MT7920, USB buffers read only',
    'IDispHDA.kext': 'IDispHDA, AppleALC fork branch acer/current: audio of the Iris Xe over USB-C',
    'USBDiskKeeper.kext': 'USBDiskKeeper, USBKeeper main: the USB disk OpenCore starts from stays attached when its port drops it at wake; needs Lilu',
    'S0ixStandby.kext': 'S0ixStandby 0.6.7 (labrouss, BSD-3-Clause), fork branch acer/current: Deep Idle standby calls and Alder/Raptor Lake defaults',
    'RealtekRTL8111.kext': 'RealtekRTL8111 2.4.2 (Mieze, GPL-2.0), fork branch acer/current: S5 Wake on LAN (Magic Packet only, PME cleanup, D0/PLL/PHY restore, warm-reboot wolCapable)',
    'S5LanWake.kext': 'S5LanWake 1.0.0 (MIT, in-repo): Lilu plugin that re-enables GPE 0x42 (RP07 LAN_WAKE#) and clears PCIEXP_WAKE_DIS on S5 power-off (-s5woloff turns it off)',
}
ACPI_COMMENTS = {'SSDT-NITRO.aml': 'NTRO device for NitroEC: EC RAM window 0xFE708500, firmware controls, Darwin only',
                 'SSDT-DEEPIDLE.aml': 'Deep Idle for macOS: \\_SB.LPS0 and \\_GPE.LXEN under Darwin, so macOS sleeps in S0. From labrouss\'s S0ixStandby',
                 'SSDT-PWRB-QE0.aml': 'Power button for macOS: the EC query _QE0 notifies PWRB under Darwin (falls through to XQE0 on other OSes), and PWRB wakes on the EC\'s GPE 0x6E',
                 'SSDT-PWRB-HIDL.aml': 'Power button EC bit for macOS: sets EC0.HIDL = 1 under Darwin, so a power button press wakes Deep Idle through EC _QE0 as a full wake',
                 'SSDT-FIXSHUTDOWN-WOL-ANV.aml': 'macOS S5 shutdown PME cleanup and RP07 LAN WoL arming; calls ZPTS for all OSes and handles Darwin S5 only'}
COMMENTS = {
    'preserve firmware MMIO 0xFF000000 containing panic CR2 0xFF09804C; hardware test pending': 'Keep the firmware MMIO at 0xFF000000: without it, a page fault at boot',
    'remove one duplicate 101-byte Acer AEVD SSDT; preserve the other original': 'Remove one of the two 101-byte Acer AEVD SSDTs; the other stays',
    'VoodooI2C waits for VoodooGPIO without a limit, not 1 s': 'VoodooI2C waits for VoodooGPIO without a limit instead of 1 s, or the trackpad can stay absent',
    'NVRAM emulata in memoria (Configuration.pdf 11.11)': 'NVRAM emulated in memory: nothing reaches the firmware flash. Loaded early, before OpenRuntime (Configuration.pdf 11.11)',
}
REFERENCE = re.compile(r'\b[A-Z]+-\d{3}\b(?: fallback)?')
# Left out: -liludbg and liludump=90, Lilu's debugging log. HDR modes, turbo and Wi-Fi 6 are on in the kexts themselves.
# keepsyms=1 stays: SimpleHDA links AppleHDA against the kernel's symbols, and without it there is no sound
BOOT_ARGS_LEFT_OUT = ['-liludbg', 'liludump=90']
BOOT_ARGS_ADDED = []
# Still listed, disabled, in the config this comes from: with AMFI on, NMLibVal takes their place
KEXTS_LEFT_OUT = ['NMAppFree.kext', 'AMFIPass.kext']
# Sleep in S0 (Deep Idle), with the power button as its wake source, is published: SSDT-DEEPIDLE (labrouss's S0ixStandby,
# BSD-3-Clause), SSDT-PWRB-QE0 and the rename of the Acer DSDT's EC0._QE0 that it needs
ACPI_LEFT_OUT = []
ACPI_PATCHES_LEFT_OUT = []
# Published off, and not in the config this comes from: the RTX's power and reset pads for macOS. On its own it switches
# nothing; with nvrtd3=2 in the boot-args the NVIDIA driver uses it to power the RTX off when idle
ACPI_ADDED = [{'Comment': 'RTX power and reset pads for macOS: needed by nvrtd3=2, changes nothing on its own', 'Enabled': False,
               'Path': 'SSDT-PEGP-PINS-ANV.aml'}]


def leave_out(cfg):
    """What is in the source config and is not published, and what is published off without being there: make applies it,
    compare does not count it."""
    cfg['Kernel']['Add'] = [k for k in cfg['Kernel']['Add'] if k['BundlePath'] not in KEXTS_LEFT_OUT]
    cfg['ACPI']['Add'] = [t for t in cfg['ACPI']['Add'] if t['Path'] not in ACPI_LEFT_OUT]
    cfg['ACPI']['Patch'] = [p for p in cfg['ACPI']['Patch'] if bytes(p['Find']) not in ACPI_PATCHES_LEFT_OUT]
    paths = [t['Path'] for t in cfg['ACPI']['Add']]
    cfg['ACPI']['Add'] += [dict(t) for t in ACPI_ADDED if t['Path'] not in paths]


def clean_comments(node):
    """Comments that only speak to whoever reads the config. OpenCore does not read them."""
    if isinstance(node, dict):
        for key, value in node.items():
            if key == 'Comment' and isinstance(value, str):
                value = re.sub(r' from ' + REFERENCE.pattern, '', value)
                value = REFERENCE.sub('', value).replace('| : ', '| ').lstrip(': ').strip()
                node[key] = COMMENTS.get(value, value)
            else:
                clean_comments(value)
    elif isinstance(node, list):
        for item in node:
            clean_comments(item)


def make(source, target, profile):
    with open(source, 'rb') as f:
        cfg = plistlib.load(f)
    leave_out(cfg)
    for key in [k for k in cfg if k.startswith('#')]:
        del cfg[key]
    generic = cfg['PlatformInfo']['Generic']
    for key in IDENTITY_KEYS:
        generic[key] = PLACEHOLDERS[key]
    for path, value in MISSING_DEFAULTS.items():
        node = cfg
        for part in path[:-1]:
            node = node[part]
        node.setdefault(path[-1], value)
    for driver in cfg['UEFI']['Drivers']:
        driver.setdefault('HideVerbose', False)
    for kext in cfg['Kernel']['Add']:
        if kext['BundlePath'] in KEXT_COMMENTS and profile == 'full':
            kext['Comment'] = KEXT_COMMENTS[kext['BundlePath']]
    for table in cfg['ACPI']['Add']:
        if table['Path'] in ACPI_COMMENTS and profile == 'full':
            table['Comment'] = ACPI_COMMENTS[table['Path']]
    clean_comments(cfg)
    uuid = '7C436110-AB2A-4BBB-A880-FE41995C9F82'
    args = cfg['NVRAM']['Add'][uuid]['boot-args'].split()
    cfg['NVRAM']['Add'][uuid]['boot-args'] = ' '.join([a for a in args if a not in BOOT_ARGS_LEFT_OUT] + [x for x in BOOT_ARGS_ADDED if x not in args])
    with open(target, 'wb') as f:
        plistlib.dump(cfg, f, sort_keys=False)
    print(f'{target}: identity replaced by placeholders')


def walk(a, b, path, report):
    if isinstance(a, dict) and isinstance(b, dict):
        for key in sorted(set(a) | set(b)):
            sub = path + '/' + key
            if key.startswith('#') or key == 'Comment':
                continue
            if key in IDENTITY_KEYS:
                report.append(('identity', sub, 'replaced' if a.get(key) != b.get(key) else 'SAME VALUE'))
            elif key not in a:
                report.append(('added', sub, repr(b[key])))
            elif key not in b:
                report.append(('REMOVED', sub, repr(a[key])))
            else:
                walk(a[key], b[key], sub, report)
    elif isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b):
            report.append(('CHANGED', path, f'{len(a)} entries => {len(b)}'))
        for i, (x, y) in enumerate(zip(a, b)):
            walk(x, y, f'{path}[{i}]', report)
    elif a != b or type(a) is not type(b):
        report.append(('CHANGED', path, f'{a!r} => {b!r}'))


def compare(source, target):
    with open(source, 'rb') as f:
        a = plistlib.load(f)
    with open(target, 'rb') as f:
        b = plistlib.load(f)
    uuid = '7C436110-AB2A-4BBB-A880-FE41995C9F82'
    args = a['NVRAM']['Add'][uuid]['boot-args'].split()
    a['NVRAM']['Add'][uuid]['boot-args'] = ' '.join([x for x in args if x not in BOOT_ARGS_LEFT_OUT] + [x for x in BOOT_ARGS_ADDED if x not in args])
    leave_out(a)
    report = []
    walk(a, b, '', report)
    expected = {'/'.join(('',) + p) for p in MISSING_DEFAULTS}
    bad = 0
    for kind, path, detail in report:
        unexpected = kind in ('REMOVED', 'CHANGED') or detail == 'SAME VALUE' or (
            kind == 'added' and path not in expected and not path.endswith('/HideVerbose'))
        bad += unexpected
        print(f'{"UNEXPECTED " if unexpected else ""}{kind:9} {path} {detail}')
    print(f'{len(report)} differences, {bad} unexpected')
    return 1 if bad else 0


def main():
    if len(sys.argv) != 4 or sys.argv[1] not in ('make', 'make-install', 'compare'):
        sys.exit(__doc__)
    mode, source, target = sys.argv[1:]
    if mode == 'compare':
        sys.exit(compare(source, target))
    make(source, target, 'install' if mode == 'make-install' else 'full')


if __name__ == '__main__':
    main()
