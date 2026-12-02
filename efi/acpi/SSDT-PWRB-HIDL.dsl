// Acer ANV15-52, macOS only: sets EC0.HIDL = 1 so the EC reports a power button press from Deep Idle as query _QE0.
// The EC sends a press as query _QE0 only while EC RAM 0x61 bit 0 (EC0.HIDL) is set. Windows' and Linux's Intel
// HID driver set it through HIDD.HDSM at load; macOS has no such driver, so the bit stays 0. With the bit set,
// SSDT-PWRB-QE0's _QE0 notifies PWRB (0x80) and AppleACPIButton hands macOS a full wake from Deep Idle. While the PC
// is awake the EC does not send _QE0, so a press while awake still has no effect.
// HIDL lives in the EC RAM window the DSDT maps as SystemMemory (EC0.ERAM, 0xFE708500), so it can be written when
// devices are initialised, without waiting for the EC driver; PWRB has no _INI of its own.
// HIDD.HRDY, which HDSM also sets, stays 0 on purpose: with it, EC query _Q02 calls HIDD.HPEM, which waits up to
// a second for a driver to collect the event. HIDD.BTLD stays 0 too, so the firmware's _QE1 (release) does nothing.
// Needs SSDT-PWRB-QE0 and its OpenCore patch _QE0 -> XQE0; no other patch.
DefinitionBlock ("", "SSDT", 2, "ACER", "ANVHIDL", 0x00000001)
{
    External (_SB_.PWRB, DeviceObj)
    External (_SB_.PC00.LPCB.EC0.HIDL, FieldUnitObj)

    If (_OSI ("Darwin"))
    {
        Scope (\_SB.PWRB)
        {
            Method (_INI, 0, NotSerialized)
            {
                \_SB.PC00.LPCB.EC0.HIDL = One
            }
        }
    }
}
