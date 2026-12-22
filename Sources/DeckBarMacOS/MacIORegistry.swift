#if os(macOS)
import CoreFoundation
import Darwin
import IOKit

enum MacIORegistry {
    static func properties(matchingServiceClass serviceClass: String, includeServiceClass: Bool = false) -> [[String:
        Any]]
    {
        var iterator = io_iterator_t()
        guard let matching = IOServiceMatching(serviceClass),
            IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var result: [[String: Any]] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var propertiesReference: Unmanaged<CFMutableDictionary>?
            guard
                IORegistryEntryCreateCFProperties(service, &propertiesReference, kCFAllocatorDefault, 0)
                    == KERN_SUCCESS,
                let propertiesObject = propertiesReference?.takeRetainedValue(),
                var properties = propertiesObject as? [String: Any]
            else {
                continue
            }
            if includeServiceClass {
                properties["IOServiceClass"] = serviceClass
            }
            if let entryName = registryEntryName(service), !entryName.isEmpty {
                properties["IORegistryEntryName"] = entryName
            }
            result.append(properties)
        }
        return result
    }

    static func registryEntryName(_ service: io_registry_entry_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 128)
        guard IORegistryEntryGetName(service, &buffer) == KERN_SUCCESS else { return nil }
        return buffer.withUnsafeBufferPointer { pointer in
            pointer.baseAddress.map { String(cString: $0) }
        }
    }
}
#endif
