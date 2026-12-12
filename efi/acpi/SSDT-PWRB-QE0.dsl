DefinitionBlock ("", "SSDT", 2, "ACER", "ANVPBQE0", 0x00000001)
{
    External (_SB_.PWRB, DeviceObj)
    External (_SB_.PC00.LPCB.EC0, DeviceObj)
    External (_SB_.PC00.LPCB.EC0.XQE0, MethodObj)

    If (_OSI ("Darwin"))
    {
        Scope (\_SB.PWRB)
        {
            Name (_PRW, Package (0x02)
            {
                0x6E,
                0x03
            })
        }
    }

    Scope (\_SB.PC00.LPCB.EC0)
    {
        Method (_QE0, 0, NotSerialized)
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PWRB, 0x80)
            }
            ElseIf (CondRefOf (\_SB.PC00.LPCB.EC0.XQE0))
            {
                \_SB.PC00.LPCB.EC0.XQE0 ()
            }
        }
    }
}
