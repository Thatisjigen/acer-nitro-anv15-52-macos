#include <Headers/kern_api.hpp>
#include <Headers/kern_patcher.hpp>
#include <Headers/kern_util.hpp>
#include <Headers/plugin_start.hpp>
#include <IOKit/IOLib.h>

static const char *kextAcpiPath[] {
    "/System/Library/Extensions/AppleACPIPlatform.kext/Contents/MacOS/AppleACPIPlatform"
};

static KernelPatcher::KextInfo kextAcpi {
    "com.apple.driver.AppleACPIPlatform",
    kextAcpiPath,
    1,
    {true},
    {},
    KernelPatcher::KextInfo::Unloaded
};

static mach_vm_address_t origAcpiEnterSleepState = 0;
static mach_vm_address_t origAcpiHwEnableAllWakeupGpes = 0;
static volatile uint8_t gPendingSleepState = 0;

static inline uint16_t pio_inw(uint16_t port) {
    uint16_t v;
    __asm__ volatile("inw %1, %0" : "=a"(v) : "Nd"(port));
    return v;
}
static inline void pio_outw(uint16_t port, uint16_t v) {
    __asm__ volatile("outw %0, %1" : : "a"(v), "Nd"(port));
}
static inline uint32_t pio_inl(uint16_t port) {
    uint32_t v;
    __asm__ volatile("inl %1, %0" : "=a"(v) : "Nd"(port));
    return v;
}
static inline void pio_outl(uint16_t port, uint32_t v) {
    __asm__ volatile("outl %0, %1" : : "a"(v), "Nd"(port));
}

static uint32_t wrapAcpiEnterSleepState(uint8_t sleepState) {
    gPendingSleepState = sleepState;
    uint32_t ret = FunctionCast(wrapAcpiEnterSleepState, origAcpiEnterSleepState)(sleepState);
    gPendingSleepState = 0;
    return ret;
}

static uint32_t wrapAcpiHwEnableAllWakeupGpes(void) {
    uint32_t ret = FunctionCast(wrapAcpiHwEnableAllWakeupGpes, origAcpiHwEnableAllWakeupGpes)();
    if (gPendingSleepState == 5) {
        /* Clear PCIEXP_WAKE_STS (W1C) and ensure PCIEXP_WAKE_DIS (bit 14) is 0. */
        pio_outw(0x1800, 0x4000);
        uint16_t pm1e = pio_inw(0x1802);
        pio_outw(0x1802, (uint16_t)(pm1e & ~0x4000U));

        /* Clear stale GPE 0x42 status (W1C) and enable GPE 0x42 (RP07 Realtek LAN_WAKE#). */
        pio_outl(0x1868, 0x00000004U);
        uint32_t gpe2 = pio_inl(0x1878);
        pio_outl(0x1878, gpe2 | 0x00000004U);
    }
    return ret;
}

static void processKext(void *, KernelPatcher &patcher, size_t index, mach_vm_address_t address, size_t size) {
    if (kextAcpi.loadIndex != index)
        return;

    KernelPatcher::RouteRequest reqs[] {
        KernelPatcher::RouteRequest("_AcpiEnterSleepState", wrapAcpiEnterSleepState, origAcpiEnterSleepState),
        KernelPatcher::RouteRequest("_AcpiHwEnableAllWakeupGpes", wrapAcpiHwEnableAllWakeupGpes, origAcpiHwEnableAllWakeupGpes),
    };
    if (patcher.routeMultiple(index, reqs, 2, address, size)) {
        SYSLOG("s5wol", "Hooked AcpiEnterSleepState & AcpiHwEnableAllWakeupGpes for GPE 0x42 S5 WoL");
    } else {
        SYSLOG("s5wol", "Failed to hook AppleACPIPlatform (%d)", patcher.getError());
        patcher.clearError();
    }
}

static const char *bootargOff[] { "-s5woloff" };
static const char *bootargDebug[] { "-s5woldbg" };
static const char *bootargBeta[] { "-s5wolbeta" };

PluginConfiguration ADDPR(config) {
    xStringify(PRODUCT_NAME),
    parseModuleVersion(xStringify(MODULE_VERSION)),
    LiluAPI::AllowNormal,
    bootargOff,
    arrsize(bootargOff),
    bootargDebug,
    arrsize(bootargDebug),
    bootargBeta,
    arrsize(bootargBeta),
    KernelVersion::Catalina,
    static_cast<KernelVersion>(99),
    []() {
        lilu.onKextLoadForce(&kextAcpi, 1, processKext, nullptr);
    }
};
