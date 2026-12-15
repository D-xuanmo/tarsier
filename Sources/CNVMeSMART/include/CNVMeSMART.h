#ifndef TARSIER_C_NVME_SMART_H
#define TARSIER_C_NVME_SMART_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TarsierNVMeSMARTResult {
    bool valid;
    bool isInternal;

    // Identification strings (NUL-terminated, trimmed ASCII)
    char modelNumber[64];
    char serialNumber[32];
    char firmwareRevision[16];
    uint64_t capacityBytes;

    // NVMe SMART / Health Information Log (NVMe Spec Section 5.10.1.2)
    uint8_t criticalWarning;
    uint16_t temperatureKelvin;
    uint8_t availableSpare;
    uint8_t availableSpareThreshold;
    uint8_t percentageUsed;

    // 128-bit little-endian counters (low/high 64-bit halves)
    uint64_t dataUnitsReadLo;
    uint64_t dataUnitsReadHi;
    uint64_t dataUnitsWrittenLo;
    uint64_t dataUnitsWrittenHi;
    uint64_t hostReadCommandsLo;
    uint64_t hostWriteCommandsLo;
    uint64_t controllerBusyTimeMinutes;
    uint64_t powerCycles;
    uint64_t powerOnHours;
    uint64_t unsafeShutdowns;
    uint64_t mediaErrors;
    uint64_t errorInfoLogEntries;
} TarsierNVMeSMARTResult;

/// Reads NVMe SMART health information from the primary NVMe drive (preferring the internal SSD).
/// Returns true if a valid NVMe SMART payload was retrieved via IOKit IONVMeSMARTInterface.
bool tarsier_read_primary_nvme_smart(TarsierNVMeSMARTResult *outResult);

#ifdef __cplusplus
}
#endif

#endif /* TARSIER_C_NVME_SMART_H */
