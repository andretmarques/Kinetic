import CoreFoundation
import Foundation
import IOKit.hid
import IOKit.hidsystem
import KineticDomain

struct KeyboardService {
    struct Identity: Equatable {
        let id: UInt64
        let model: String

        init?(id: UInt64, vendor: UInt64, product: UInt64, page: UInt64, usage: UInt64, conforms: Bool) {
            guard id != 0, vendor > 0, vendor <= UInt32.max, product <= UInt32.max,
                  Int(vendor) != DeviceInfo.appleVendorID, page == 1, usage == 6, conforms else { return nil }
            self.id = id
            model = DeviceInfo.key(kind: .keyboard, vendorID: Int(vendor), productID: Int(product))
        }
    }

    static func unsigned(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
              !["d", "f"].contains(String(cString: number.objCType)) else { return nil }
        return UInt64(number.stringValue)
    }

    static func connected() throws -> [KeyboardService] {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else {
            throw CocoaError(.fileReadUnknown)
        }
        let property = kIOHIDUserKeyUsageMapKey as CFString
        return services.map { service in
            func integer(_ key: String) -> UInt64? {
                unsigned(IOHIDServiceClientCopyProperty(service, key as CFString))
            }
            return KeyboardService(
                identity: {
                    guard let id = unsigned(IOHIDServiceClientGetRegistryID(service)),
                          let vendor = integer(kIOHIDVendorIDKey), let product = integer(kIOHIDProductIDKey),
                          let page = integer(kIOHIDPrimaryUsagePageKey), let usage = integer(kIOHIDPrimaryUsageKey)
                    else { return nil }
                    return Identity(id: id, vendor: vendor, product: product, page: page, usage: usage,
                                    conforms: IOHIDServiceClientConformsTo(service, 1, 6) != 0)
                },
                read: { withExtendedLifetime(client) { IOHIDServiceClientCopyProperty(service, property) } },
                write: { rows in
                    withExtendedLifetime(client) { IOHIDServiceClientSetProperty(service, property, rows as CFArray) }
                }
            )
        }
    }

    let identity: () -> Identity?
    let read: () throws -> Any?
    let write: ([[String: UInt64]]) -> Bool
}
