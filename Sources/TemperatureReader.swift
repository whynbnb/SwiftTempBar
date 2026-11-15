import Foundation

// 无状态读取器：只依赖常量与运行时加载的函数指针，可安全地在后台队列使用。
final class TemperatureReader: Sendable {
    func readTemperature(mode: DisplayMode) -> Double? {
        Self.hottestTemperature(mode: mode)
    }
}

enum DisplayMode: Hashable, Sendable {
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

    // 核心 die 温度（PMU tdie*）。比 tdev / ACC 更贴近核心真实温度，且传感器数量更少（M4 上 14 vs 22）。
    static func isCoreCPUTempName(_ name: String) -> Bool {
        name.hasPrefix("PMU tdie")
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
    // 关键优化：copyProperty(名字) 极廉价、copyEvent(读取温度) 极昂贵（约 1.3ms/个）。
    // 因此先按名字筛选，只对命中的传感器读取事件。
    //
    // CPU 还分两轮：先只读核心 die 温度（PMU tdie*，M4 上 14 个），有结果就返回；
    // 只有在没有 tdie 的机型上才退回到全量 CPU 谓词（tdev / ACC / 含 CPU），作为兜底。
    static func hottestTemperature(mode: DisplayMode) -> Double? {
        guard let create = HIDAPI.create,
              let setMatching = HIDAPI.setMatching,
              let copyServices = HIDAPI.copyServices,
              let copyProperty = HIDAPI.copyProperty,
              let copyEvent = HIDAPI.copyEvent,
              let getFloatValue = HIDAPI.getFloatValue
        else { return nil }

        // 不缓存 HID 客户端：私有 API 行为不确定，缓存 system/services 可能导致
        // 传感器热插拔后读不到数据。每次重建更安全，单次开销可接受（约 1.3ms）。
        guard let system = create(kCFAllocatorDefault) else { return nil }
        _ = setMatching(system, thermalMatchingDict)
        guard let services = copyServices(system)?.takeRetainedValue() else { rawRelease(system); return nil }

        let field = Int32(kIOHIDEventTypeTemperature << 16)

        func scan(_ accept: (String) -> Bool) -> Double? {
            var hottest: Double?
            let count = CFArrayGetCount(services)
            for i in 0..<count {
                guard let raw = CFArrayGetValueAtIndex(services, i) else { continue }
                let ptr = UnsafeMutableRawPointer(mutating: raw)
                guard let name = copyProperty(ptr, "Product" as CFString)?.takeRetainedValue() as? String else { continue }
                guard accept(name) else { continue }
                guard let event = copyEvent(ptr, kIOHIDEventTypeTemperature, 0, 0) else { continue }
                let value = getFloatValue(event, field)
                rawRelease(event)
                guard value >= 0.0 && value < 110.0 else { continue }
                // 不能用 (hottest ?? 0) 作比较基准：首个读数恰好为 0 时会被丢弃。
                if let current = hottest {
                    if value > current { hottest = value }
                } else {
                    hottest = value
                }
            }
            return hottest
        }

        let result: Double?
        switch mode {
        case .cpu:
            // 第一轮只读 die 温度；空结果才走全量兜底（老机型 / 命名差异）。
            result = scan(isCoreCPUTempName) ?? scan(isLikelyCPUName)
        case .gpu:
            result = scan(isLikelyGPUName)
        }
        rawRelease(system)
        return result
    }
}
