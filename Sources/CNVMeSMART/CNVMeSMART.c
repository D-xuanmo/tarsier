#include "CNVMeSMART.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <ctype.h>
#include <string.h>

static void copy_trimmed_ascii(const uint8_t *src, size_t srcLen, char *dst, size_t dstLen) {
    if (dst == NULL || dstLen == 0) {
        return;
    }
    dst[0] = '\0';
    if (src == NULL || srcLen == 0) {
        return;
    }

    size_t start = 0;
    while (start < srcLen && (src[start] == ' ' || src[start] == '\t' || src[start] == '\0')) {
        start++;
    }
    size_t end = srcLen;
    while (end > start && (src[end - 1] == ' ' || src[end - 1] == '\t' || src[end - 1] == '\0' || src[end - 1] == '\r' || src[end - 1] == '\n')) {
        end--;
    }

    size_t outIdx = 0;
    for (size_t i = start; i < end && outIdx + 1 < dstLen; i++) {
        uint8_t ch = src[i];
        if (ch >= 0x20 && ch <= 0x7E) {
            dst[outIdx++] = (char)ch;
        }
    }
    dst[outIdx] = '\0';
}

static bool copy_cfstring_trimmed(CFTypeRef ref, char *dst, size_t dstLen) {
    if (ref == NULL || CFGetTypeID(ref) != CFStringGetTypeID() || dst == NULL || dstLen == 0) {
        return false;
    }
    char buf[128];
    if (!CFStringGetCString((CFStringRef)ref, buf, sizeof(buf), kCFStringEncodingUTF8)) {
        return false;
    }
    copy_trimmed_ascii((const uint8_t *)buf, strlen(buf), dst, dstLen);
    return dst[0] != '\0';
}

static uint16_t read_u16_unaligned(const void *ptr) {
    uint16_t val = 0;
    memcpy(&val, ptr, sizeof(val));
    return val;
}

static uint64_t read_u64_unaligned(const void *ptr) {
    uint64_t val = 0;
    memcpy(&val, ptr, sizeof(val));
    return val;
}

static void populate_registry_metadata(io_service_t service, TarsierNVMeSMARTResult *result) {
    // 1. Model Number fallback via IORegistry (search self & parents, then children)
    if (result->modelNumber[0] == '\0') {
        CFTypeRef modelProp = IORegistryEntrySearchCFProperty(
            service, kIOServicePlane, CFSTR("Model Number"), kCFAllocatorDefault,
            kIORegistryIterateRecursively | kIORegistryIterateParents
        );
        if (modelProp != NULL) {
            copy_cfstring_trimmed(modelProp, result->modelNumber, sizeof(result->modelNumber));
            CFRelease(modelProp);
        }
    }

    if (result->modelNumber[0] == '\0' || result->firmwareRevision[0] == '\0') {
        CFTypeRef devChar = IORegistryEntrySearchCFProperty(
            service, kIOServicePlane, CFSTR("Device Characteristics"), kCFAllocatorDefault,
            kIORegistryIterateRecursively | kIORegistryIterateParents
        );
        if (devChar != NULL) {
            if (CFGetTypeID(devChar) == CFDictionaryGetTypeID()) {
                CFDictionaryRef dict = (CFDictionaryRef)devChar;
                if (result->modelNumber[0] == '\0') {
                    copy_cfstring_trimmed(
                        CFDictionaryGetValue(dict, CFSTR("Product Name")),
                        result->modelNumber,
                        sizeof(result->modelNumber)
                    );
                }
                if (result->firmwareRevision[0] == '\0') {
                    copy_cfstring_trimmed(
                        CFDictionaryGetValue(dict, CFSTR("Product Revision Level")),
                        result->firmwareRevision,
                        sizeof(result->firmwareRevision)
                    );
                }
                if (result->serialNumber[0] == '\0') {
                    copy_cfstring_trimmed(
                        CFDictionaryGetValue(dict, CFSTR("Serial Number")),
                        result->serialNumber,
                        sizeof(result->serialNumber)
                    );
                }
            }
            CFRelease(devChar);
        }
    }

    // 2. Check whether this NVMe device is internal
    CFTypeRef protoChar = IORegistryEntrySearchCFProperty(
        service, kIOServicePlane, CFSTR("Protocol Characteristics"), kCFAllocatorDefault,
        kIORegistryIterateRecursively | kIORegistryIterateParents
    );
    if (protoChar != NULL) {
        if (CFGetTypeID(protoChar) == CFDictionaryGetTypeID()) {
            CFTypeRef location = CFDictionaryGetValue((CFDictionaryRef)protoChar, CFSTR("Physical Interconnect Location"));
            char locBuf[32] = {0};
            if (copy_cfstring_trimmed(location, locBuf, sizeof(locBuf))) {
                if (strcasecmp(locBuf, "Internal") == 0) {
                    result->isInternal = true;
                }
            }
        }
        CFRelease(protoChar);
    }

    if (!result->isInternal) {
        if (IOObjectConformsTo(service, "IOEmbeddedNVMeBlockDevice") ||
            IOObjectConformsTo(service, "AppleNVMeController") ||
            strncasecmp(result->modelNumber, "APPLE SSD", 9) == 0) {
            result->isInternal = true;
        }
    }

    // 3. Physical drive capacity (from child IOMedia Size property)
    CFTypeRef sizeProp = IORegistryEntrySearchCFProperty(
        service, kIOServicePlane, CFSTR("Size"), kCFAllocatorDefault,
        kIORegistryIterateRecursively
    );
    if (sizeProp != NULL) {
        if (CFGetTypeID(sizeProp) == CFNumberGetTypeID()) {
            int64_t sz = 0;
            if (CFNumberGetValue((CFNumberRef)sizeProp, kCFNumberSInt64Type, &sz) && sz > 0) {
                result->capacityBytes = (uint64_t)sz;
            }
        }
        CFRelease(sizeProp);
    }
}

static bool read_service_nvme_smart(io_service_t service, TarsierNVMeSMARTResult *result) {
    memset(result, 0, sizeof(*result));

    IOCFPlugInInterface **plugInInterface = NULL;
    SInt32 score = 0;
    kern_return_t kr = IOCreatePlugInInterfaceForService(
        service,
        kIONVMeSMARTUserClientTypeID,
        kIOCFPlugInInterfaceID,
        &plugInInterface,
        &score
    );
    if (kr != kIOReturnSuccess || plugInInterface == NULL) {
        return false;
    }

    IONVMeSMARTInterface **smartInterface = NULL;
    HRESULT hr = (*plugInInterface)->QueryInterface(
        plugInInterface,
        CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
        (LPVOID *)&smartInterface
    );
    if (hr != S_OK || smartInterface == NULL) {
        IODestroyPlugInInterface(plugInInterface);
        return false;
    }

    NVMeSMARTData smartData;
    memset(&smartData, 0, sizeof(smartData));
    IOReturn smartStatus = (*smartInterface)->SMARTReadData(smartInterface, &smartData);
    if (smartStatus == kIOReturnSuccess) {
        result->valid = true;
        result->criticalWarning = smartData.CRITICAL_WARNING;
        result->temperatureKelvin = read_u16_unaligned(&smartData.TEMPERATURE);
        result->availableSpare = smartData.AVAILABLE_SPARE;
        result->availableSpareThreshold = smartData.AVAILABLE_SPARE_THRESHOLD;
        result->percentageUsed = smartData.PERCENTAGE_USED;

        result->dataUnitsReadLo = read_u64_unaligned(&smartData.DATA_UNITS_READ[0]);
        result->dataUnitsReadHi = read_u64_unaligned(&smartData.DATA_UNITS_READ[1]);
        result->dataUnitsWrittenLo = read_u64_unaligned(&smartData.DATA_UNITS_WRITTEN[0]);
        result->dataUnitsWrittenHi = read_u64_unaligned(&smartData.DATA_UNITS_WRITTEN[1]);
        result->hostReadCommandsLo = read_u64_unaligned(&smartData.HOST_READ_COMMANDS[0]);
        result->hostWriteCommandsLo = read_u64_unaligned(&smartData.HOST_WRITE_COMMANDS[0]);
        result->controllerBusyTimeMinutes = read_u64_unaligned(&smartData.CONTROLLER_BUSY_TIME[0]);
        result->powerCycles = read_u64_unaligned(&smartData.POWER_CYCLES[0]);
        result->powerOnHours = read_u64_unaligned(&smartData.POWER_ON_HOURS[0]);
        result->unsafeShutdowns = read_u64_unaligned(&smartData.UNSAFE_SHUTDOWNS[0]);
        result->mediaErrors = read_u64_unaligned(&smartData.MEDIA_ERRORS[0]);
        result->errorInfoLogEntries = read_u64_unaligned(&smartData.NUM_ERROR_INFO_LOG_ENTRIES[0]);

        NVMeIdentifyControllerStruct identifyCtrl;
        memset(&identifyCtrl, 0, sizeof(identifyCtrl));
        if ((*smartInterface)->GetIdentifyData(smartInterface, &identifyCtrl, 0) == kIOReturnSuccess) {
            copy_trimmed_ascii(
                identifyCtrl.MODEL_NUMBER,
                sizeof(identifyCtrl.MODEL_NUMBER),
                result->modelNumber,
                sizeof(result->modelNumber)
            );
            copy_trimmed_ascii(
                identifyCtrl.SERIAL_NUMBER,
                sizeof(identifyCtrl.SERIAL_NUMBER),
                result->serialNumber,
                sizeof(result->serialNumber)
            );
            copy_trimmed_ascii(
                identifyCtrl.FW_REVISION,
                sizeof(identifyCtrl.FW_REVISION),
                result->firmwareRevision,
                sizeof(result->firmwareRevision)
            );
        }

        populate_registry_metadata(service, result);
    }

    (*smartInterface)->Release(smartInterface);
    IODestroyPlugInInterface(plugInInterface);
    return result->valid;
}

bool tarsier_read_primary_nvme_smart(TarsierNVMeSMARTResult *outResult) {
    if (outResult == NULL) {
        return false;
    }
    memset(outResult, 0, sizeof(*outResult));

    CFMutableDictionaryRef matching = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        0,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );
    if (matching == NULL) {
        return false;
    }
    CFDictionarySetValue(matching, CFSTR(kIOPropertyNVMeSMARTCapableKey), kCFBooleanTrue);

    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator);
    if (kr != KERN_SUCCESS || iterator == IO_OBJECT_NULL) {
        return false;
    }

    bool hasFallback = false;
    TarsierNVMeSMARTResult fallback;
    memset(&fallback, 0, sizeof(fallback));

    io_service_t service = IO_OBJECT_NULL;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        TarsierNVMeSMARTResult candidate;
        bool ok = read_service_nvme_smart(service, &candidate);
        IOObjectRelease(service);

        if (!ok) {
            continue;
        }
        if (candidate.isInternal) {
            *outResult = candidate;
            IOObjectRelease(iterator);
            return true;
        }
        if (!hasFallback) {
            fallback = candidate;
            hasFallback = true;
        }
    }

    IOObjectRelease(iterator);
    if (hasFallback) {
        *outResult = fallback;
        return true;
    }
    return false;
}
