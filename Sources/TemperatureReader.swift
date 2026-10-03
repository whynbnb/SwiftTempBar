import Foundation

final class TemperatureReader {
    func readTemperature(mode: DisplayMode) -> Double? {
        Self.hottestTemperature(mode: mode)
    }
}

enum DisplayMode: Hashable {
    case cpu
    case gpu
}

private extension TemperatureReader {
    static func isLikelyCPUName(_ name: String) -> Bool {
        name.hasPrefix("PMU tdie") ||
        name.hasPrefix("PMU tdev") ||
        name.hasPrefix("pACC MTR Temp") ||
        name.hasPrefix("eACC MTR Temp") ||
        name.contains("CPU")
    }

    static func isLikelyGPUName(_ name: String) -> Bool {
        name.hasPrefix("GPU MTR Temp Sensor") ||
        name.contains("GPU") ||
        name.hasPrefix("PMU2 tdie") ||
        name.hasPrefix("PMU2 tdev")
    }
}

private enum HIDAPI {
    // dlopen 句柄只初始化一次且永不变更，跨线程只读，安全。
    nonisolated(unsafe) private static let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)

    typealias CreateFunc = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    typealias SetMatchingFunc = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Int32
    typealias CopyServicesFunc = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    typealias CopyPropertyFunc = @convention(c) (UnsafeMutableRawPointer, CFString) -> Unmanaged<AnyObject>?
    typealias CopyEventFunc = @convention(c) (UnsafeMutableRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    typealias GetFloatValueFunc = @convention(c) (UnsafeMutableRawPointer, Int32) -> Double

    static let create: CreateFunc? = load("IOHIDEventSystemClientCreate")
    static let setMatching: SetMatchingFunc? = load("IOHIDEventSystemClientSetMatching")
    static let copyServices: CopyServicesFunc? = load("IOHIDEventSystemClientCopyServices")
    static let copyProperty: CopyPropertyFunc? = load("IOHIDServiceClientCopyProperty")
    static let copyEvent: CopyEventFunc? = load("IOHIDServiceClientCopyEvent")
    static let getFloatValue: GetFloatValueFunc? = load("IOHIDEventGetFloatValue")

    private static func load<T>(_ name: String) -> T? {
        guard let handle, let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }
}

private let kIOHIDEventTypeTemperature: Int64 = 15

// CFDictionary 非 Sendable，但该字典只读且只初始化一次，跨线程只读，安全。
nonisolated(unsafe) private let thermalMatchingDict: CFDictionary = {
    var page: Int32 = 0xff00
    var usage: Int32 = 5
    let pageNum = CFNumberCreate(kCFAllocatorDefault, .sInt32Type, &page) as CFNumber
    let usageNum = CFNumberCreate(kCFAllocatorDefault, .sInt32Type, &usage) as CFNumber
    return [
        "PrimaryUsagePage" as CFString: pageNum,
        "PrimaryUsage" as CFString: usageNum
    ] as CFDictionary
}()

private func rawRelease(_ ptr: UnsafeMutableRawPointer) {
    Unmanaged<CFTypeRef>.fromOpaque(ptr).release()
}

private extension TemperatureReader {
    // 关键优化：copyProperty(名字) 极廉价、copyEvent(读取温度) 极昂贵（约 1ms/个）。
    // 因此先按名字匹配当前模式，仅对匹配的传感器读取事件；结果与「全读后再筛选」完全一致。
    static func hottestTemperature(mode: DisplayMode) -> Double? {
        guard let create = HIDAPI.create,
              let setMatching = HIDAPI.setMatching,
              let copyServices = HIDAPI.copyServices,
              let copyProperty = HIDAPI.copyProperty,
              let copyEvent = HIDAPI.copyEvent,
              let getFloatValue = HIDAPI.getFloatValue
        else { return nil }

        // 不缓存 HID 客户端：私有 API 行为不确定，缓存 system/services 可能导致
        // 传感器热插拔后读不到数据。每次重建更安全，单次开销可接受。
        guard let system = create(kCFAllocatorDefault) else { return nil }
        _ = setMatching(system, thermalMatchingDict)
        guard let services = copyServices(system)?.takeRetainedValue() else { rawRelease(system); return nil }

        var hottest: Double?
        let count = CFArrayGetCount(services)
        let field = Int32(kIOHIDEventTypeTemperature << 16)
        for i in 0..<count {
            let ptr = UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(services, i))!
            let name: String
            if let ref = copyProperty(ptr, "Product" as CFString) {
                name = ref.takeRetainedValue() as? String ?? "noname"
            } else {
                name = "noname"
            }
            let match = switch mode {
            case .cpu: isLikelyCPUName(name)
            case .gpu: isLikelyGPUName(name)
            }
            guard match else { continue }
            if let event = copyEvent(ptr, kIOHIDEventTypeTemperature, 0, 0) {
                let value = getFloatValue(event, field)
                rawRelease(event)
                if value >= 0.0 && value < 110.0 && value > (hottest ?? 0) {
                    hottest = value
                }
            }
        }
        rawRelease(system)
        return hottest
    }
}
