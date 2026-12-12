/*
 * macOS-only S5 shutdown PME cleanup and LAN WoL arming for Acer Nitro ANV15-52.
 * Disarms non-LAN wake PME sources (XHCI, TXHC, XDCI, HDAS, CNVW, TDM0, TDM1, RP05)
 * and arms RP07 (Realtek Ethernet 10EC:2600, GPE 0x42) for S5 Magic Packet WoL.
 *
 * Requires OpenCore ACPI patch: _PTS(1) -> ZPTS(1)
 *   Find:    5F 50 54 53 01
 *   Replace: 5A 50 54 53 01
 */
DefinitionBlock ("", "SSDT", 2, "ACRNTR", "PTSWOL", 0x00000002)
{
    External (ZPTS, MethodObj)
    External (_SB_.IETM, DeviceObj)
    External (_SB_.PC00.XHCI.DVID, FieldUnitObj)
    External (_SB_.PC00.XHCI.PMEE, FieldUnitObj)
    External (_SB_.PC00.XHCI.PMES, FieldUnitObj)
    External (_SB_.PC00.TXHC.VDID, FieldUnitObj)
    External (_SB_.PC00.TXHC.PMEE, FieldUnitObj)
    External (_SB_.PC00.TXHC.PMES, FieldUnitObj)
    External (_SB_.PC00.XDCI.DVID, FieldUnitObj)
    External (_SB_.PC00.XDCI.PMEE, FieldUnitObj)
    External (_SB_.PC00.XDCI.PMES, FieldUnitObj)
    External (_SB_.PC00.HDAS.VDID, FieldUnitObj)
    External (_SB_.PC00.HDAS.PMEE, FieldUnitObj)
    External (_SB_.PC00.HDAS.PMES, FieldUnitObj)
    External (_SB_.PC00.CNVW.PMEE, FieldUnitObj)
    External (_SB_.PC00.CNVW.PMES, FieldUnitObj)
    External (_SB_.PC00.TDM0.VDID, FieldUnitObj)
    External (_SB_.PC00.TDM0.PMEE, FieldUnitObj)
    External (_SB_.PC00.TDM0.PMES, FieldUnitObj)
    External (_SB_.PC00.TDM1.VDID, FieldUnitObj)
    External (_SB_.PC00.TDM1.PMEE, FieldUnitObj)
    External (_SB_.PC00.TDM1.PMES, FieldUnitObj)
    External (_SB_.PC00.RP05.VDID, FieldUnitObj)
    External (_SB_.PC00.RP05.PMEX, FieldUnitObj)
    External (_SB_.PC00.RP05.PMSX, FieldUnitObj)
    External (_SB_.PC00.RP07, DeviceObj)
    External (_SB_.PC00.RP07.VDID, FieldUnitObj)
    External (_SB_.PC00.RP07.D3HT, FieldUnitObj)
    External (_SB_.PC00.RP07.PMEX, FieldUnitObj)
    External (_SB_.PC00.RP07.PMSX, FieldUnitObj)
    External (_SB_.PC00.RP07.PXSX, DeviceObj)
    External (_SB_.PC00.RP07.PXSX.DVID, FieldUnitObj)

    /* Prevent OEM _PTS from aborting with AE_NOT_FOUND on \_SB.IETM.RDPF. */
    If (_OSI ("Darwin"))
    {
        Scope (\_SB.IETM)
        {
            Name (RDPF, Zero)
        }

        Scope (\_SB.PC00.RP07)
        {
            OperationRegion (R7PM, PCI_Config, 0x5C, 0x4C)
            Field (R7PM, AnyAcc, NoLock, Preserve)
            {
                RCTL,   16,
                Offset (0x04),
                RSTS,   32,
                Offset (0x48),
                R7CS,   16
            }
        }

        Scope (\_SB.PC00.RP07.PXSX)
        {
            OperationRegion (PXPM, PCI_Config, 0x44, 0x02)
            Field (PXPM, WordAcc, NoLock, Preserve)
            {
                PXCS,   16
            }
        }
    }

    OperationRegion (PM1W, SystemIO, 0x1800, 0x04)
    Field (PM1W, WordAcc, NoLock, Preserve)
    {
        PM1S,   16,
        PM1E,   16
    }

    OperationRegion (GP0W, SystemIO, 0x1868, 0x14)
    Field (GP0W, DWordAcc, NoLock, Preserve)
    {
        G0S2,   32,
        Offset (0x10),
        G0E2,   32
    }

    Method (_PTS, 1, NotSerialized)
    {
        ZPTS (Arg0)

        If ((_OSI ("Darwin") && (Arg0 == 0x05)))
        {
            /* 1. Disarm non-LAN PME wake sources after OEM _PTS(5). */
            If (CondRefOf (\_SB.PC00.XHCI.PMEE))
            {
                If ((\_SB.PC00.XHCI.DVID != 0xFFFF))
                {
                    \_SB.PC00.XHCI.PMEE = Zero
                    \_SB.PC00.XHCI.PMES = One
                }
            }

            If (CondRefOf (\_SB.PC00.TXHC.PMEE))
            {
                If ((\_SB.PC00.TXHC.VDID != 0xFFFFFFFF))
                {
                    \_SB.PC00.TXHC.PMEE = Zero
                    \_SB.PC00.TXHC.PMES = One
                }
            }

            If (CondRefOf (\_SB.PC00.XDCI.PMEE))
            {
                If ((\_SB.PC00.XDCI.DVID != 0xFFFF))
                {
                    \_SB.PC00.XDCI.PMEE = Zero
                    \_SB.PC00.XDCI.PMES = One
                }
            }

            If (CondRefOf (\_SB.PC00.HDAS.PMEE))
            {
                If ((\_SB.PC00.HDAS.VDID != 0xFFFFFFFF))
                {
                    \_SB.PC00.HDAS.PMEE = Zero
                    \_SB.PC00.HDAS.PMES = One
                }
            }

            If (CondRefOf (\_SB.PC00.CNVW.PMEE))
            {
                \_SB.PC00.CNVW.PMEE = Zero
                \_SB.PC00.CNVW.PMES = One
            }

            If (CondRefOf (\_SB.PC00.TDM0.PMEE))
            {
                If ((\_SB.PC00.TDM0.VDID != 0xFFFFFFFF))
                {
                    \_SB.PC00.TDM0.PMEE = Zero
                    \_SB.PC00.TDM0.PMES = One
                }
            }

            If (CondRefOf (\_SB.PC00.TDM1.PMEE))
            {
                If ((\_SB.PC00.TDM1.VDID != 0xFFFFFFFF))
                {
                    \_SB.PC00.TDM1.PMEE = Zero
                    \_SB.PC00.TDM1.PMES = One
                }
            }

            If (CondRefOf (\_SB.PC00.RP05.PMEX))
            {
                If ((\_SB.PC00.RP05.VDID != 0xFFFFFFFF))
                {
                    \_SB.PC00.RP05.PMEX = Zero
                    \_SB.PC00.RP05.PMSX = One
                }
            }

            /* 2. Arm RP07 (Realtek Ethernet 10EC:2600) and GPE 0x42 for S5 WoL. */
            If (CondRefOf (\_SB.PC00.RP07.VDID))
            {
                If ((\_SB.PC00.RP07.VDID != 0xFFFFFFFF))
                {
                    /* Temporarily ensure RP07 is in D0 to reach PXSX config space. */
                    \_SB.PC00.RP07.D3HT = Zero
                    Stall (0x64)

                    If (CondRefOf (\_SB.PC00.RP07.PXSX.PXCS))
                    {
                        If ((\_SB.PC00.RP07.PXSX.DVID == 0x260010EC))
                        {
                            /* Clear stale PME_Sts (W1C), then set PME_En + D3hot. */
                            \_SB.PC00.RP07.PXSX.PXCS = 0x8000
                            \_SB.PC00.RP07.PXSX.PXCS = 0x8103
                        }
                    }

                    /* Clear stale RP07 PME status, enable PME SCI/interrupt, enter D3hot + PME_En. */
                    \_SB.PC00.RP07.PMSX = One
                    \_SB.PC00.RP07.RSTS = 0x00010000
                    \_SB.PC00.RP07.PMEX = One
                    \_SB.PC00.RP07.RCTL |= 0x0008
                    \_SB.PC00.RP07.R7CS = 0x8103
                }
            }

            /* Ensure PCIEXP_WAKE_DIS (PM1_EN bit 14) is clear and GPE 0x42 (RP07) is enabled. */
            PM1S = 0x4000
            PM1E &= 0xBFFF
            G0S2 = 0x00000004
            G0E2 |= 0x00000004
        }
    }
}
