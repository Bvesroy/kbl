import Foundation
import ObjectiveC.runtime

guard let handle = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) else {
    fputs("Failed to load CoreBrightness.framework\n", stderr)
    exit(1)
}
defer { dlclose(handle) }

guard let cls: AnyClass = NSClassFromString("KeyboardBrightnessClient") else {
    fputs("KeyboardBrightnessClient class not found\n", stderr)
    exit(1)
}

let client = (cls as! NSObject.Type).init()

typealias GetFloatFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
typealias GetDoubleFn = @convention(c) (AnyObject, Selector, UInt64) -> Double
typealias GetBoolFn = @convention(c) (AnyObject, Selector, UInt64) -> Bool
typealias SetBrightnessCommitFn = @convention(c) (AnyObject, Selector, Float, Int32, Bool, UInt64) -> Bool
typealias SetBoolFn = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool
typealias SetDoubleFn = @convention(c) (AnyObject, Selector, Double, UInt64) -> Bool

let copyIDsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
let ids = client.perform(copyIDsSel)?.takeRetainedValue() as? [NSNumber] ?? []
let kbID: UInt64 = ids.first?.uint64Value ?? 1

let getSel = NSSelectorFromString("brightnessForKeyboard:")
let setCommitSel = NSSelectorFromString("setBrightness:fadeSpeed:commit:forKeyboard:")
let suspendSel = NSSelectorFromString("suspendIdleDimming:forKeyboard:")
let isSuspendedSel = NSSelectorFromString("isIdleDimmingSuspendedOnKeyboard:")
let isDimmedSel = NSSelectorFromString("isBacklightDimmedOnKeyboard:")
let isSuppressedSel = NSSelectorFromString("isBacklightSuppressedOnKeyboard:")
let isSaturatedSel = NSSelectorFromString("isBacklightSaturatedOnKeyboard:")
let isAutoSel = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
let enableAutoSel = NSSelectorFromString("enableAutoBrightness:forKeyboard:")
let isAmbientSel = NSSelectorFromString("isAmbientFeatureAvailableOnKeyboard:")
let isBuiltInSel = NSSelectorFromString("isKeyboardBuiltIn:")
let idleDimTimeSel = NSSelectorFromString("idleDimTimeForKeyboard:")
let setIdleDimTimeSel = NSSelectorFromString("setIdleDimTime:forKeyboard:")

func fn<T>(_ sel: Selector, as type: T.Type) -> T {
    guard let imp = class_getMethodImplementation(cls, sel) else {
        fputs("Missing selector \(NSStringFromSelector(sel))\n", stderr)
        exit(1)
    }
    return unsafeBitCast(imp, to: type)
}

let getFn = fn(getSel, as: GetFloatFn.self)
let setCommitFn = fn(setCommitSel, as: SetBrightnessCommitFn.self)
let suspendFn = fn(suspendSel, as: SetBoolFn.self)
let isSuspendedFn = fn(isSuspendedSel, as: GetBoolFn.self)
let isDimmedFn = fn(isDimmedSel, as: GetBoolFn.self)
let isSuppressedFn = fn(isSuppressedSel, as: GetBoolFn.self)
let isSaturatedFn = fn(isSaturatedSel, as: GetBoolFn.self)
let isAutoFn = fn(isAutoSel, as: GetBoolFn.self)
let enableAutoFn = fn(enableAutoSel, as: SetBoolFn.self)
let isAmbientFn = fn(isAmbientSel, as: GetBoolFn.self)
let isBuiltInFn = fn(isBuiltInSel, as: GetBoolFn.self)
let idleDimTimeFn = fn(idleDimTimeSel, as: GetDoubleFn.self)
let setIdleDimTimeFn = fn(setIdleDimTimeSel, as: SetDoubleFn.self)

func clamp(_ value: Float) -> Float {
    return min(1.0, max(0.0, value))
}

func configuredDefaultStep() -> Float {
    let configURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/kb-brightness/config.json")
    guard
        let data = try? Data(contentsOf: configURL),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let stepNum = obj["step"] as? NSNumber
    else {
        return 0.005
    }
    let val = stepNum.floatValue
    return (val > 0.0 && val <= 1.0) ? val : 0.005
}

func parseBoolArg(_ s: String) -> Bool? {
    switch s.lowercased() {
    case "1", "true", "on", "yes": return true
    case "0", "false", "off", "no": return false
    default: return nil
    }
}

func printStatusJSON() {
    let payload: [String: Any] = [
        "keyboard_id": kbID,
        "brightness": Double(clamp(getFn(client, getSel, kbID))),
        "auto_brightness": isAutoFn(client, isAutoSel, kbID),
        "idle_dim_time": idleDimTimeFn(client, idleDimTimeSel, kbID),
        "idle_dim_suspended": isSuspendedFn(client, isSuspendedSel, kbID),
        "dimmed": isDimmedFn(client, isDimmedSel, kbID),
        "suppressed": isSuppressedFn(client, isSuppressedSel, kbID),
        "saturated": isSaturatedFn(client, isSaturatedSel, kbID),
        "ambient_available": isAmbientFn(client, isAmbientSel, kbID),
        "built_in": isBuiltInFn(client, isBuiltInSel, kbID),
        "default_step": Double(configuredDefaultStep()),
    ]
    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
       let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

let args = CommandLine.arguments
let command = args.count > 1 ? args[1] : "get"

switch command {
case "get":
    print(String(format: "%.4f", clamp(getFn(client, getSel, kbID))))
    exit(0)
case "status":
    printStatusJSON()
    exit(0)
case "auto":
    guard args.count >= 3, let val = parseBoolArg(args[2]) else {
        fputs("Usage: kb-brightness auto <on|off>\n", stderr)
        exit(2)
    }
    _ = enableAutoFn(client, enableAutoSel, val, kbID)
    usleep(50_000)
    print(isAutoFn(client, isAutoSel, kbID) ? "on" : "off")
    exit(0)
case "suspend":
    guard args.count >= 3, let val = parseBoolArg(args[2]) else {
        fputs("Usage: kb-brightness suspend <on|off>\n", stderr)
        exit(2)
    }
    _ = suspendFn(client, suspendSel, val, kbID)
    usleep(50_000)
    print(isSuspendedFn(client, isSuspendedSel, kbID) ? "on" : "off")
    exit(0)
case "idle":
    guard args.count >= 3, let sec = Double(args[2]), sec >= 0 else {
        fputs("Usage: kb-brightness idle <seconds>\n", stderr)
        exit(2)
    }
    _ = setIdleDimTimeFn(client, setIdleDimTimeSel, sec, kbID)
    usleep(50_000)
    print(String(format: "%.1f", idleDimTimeFn(client, idleDimTimeSel, kbID)))
    exit(0)
default:
    break
}

let current = clamp(getFn(client, getSel, kbID))
var target: Float = current
var fadeMs: Int32 = 0

switch command {
case "set":
    guard args.count >= 3, let val = Float(args[2]) else {
        fputs("Usage: kb-brightness set <0.0..1.0> [fade_ms]\n", stderr)
        exit(2)
    }
    target = clamp(val)
    if args.count >= 4, let ms = Int32(args[3]), ms >= 0 {
        fadeMs = ms
    }
case "up":
    let step: Float = (args.count >= 3 ? Float(args[2]) : nil) ?? configuredDefaultStep()
    target = clamp(current + step)
case "down":
    let step: Float = (args.count >= 3 ? Float(args[2]) : nil) ?? configuredDefaultStep()
    target = clamp(current - step)
case "toggle":
    let onLevel: Float = (args.count >= 3 ? Float(args[2]) : nil) ?? 0.5
    target = current > 0.001 ? 0.0 : clamp(onLevel)
default:
    fputs("Usage: kb-brightness [get | status | set <0.0..1.0> [fade_ms] | up [step] | down [step] | toggle [level] | auto <on|off> | suspend <on|off> | idle <seconds>]\n", stderr)
    exit(2)
}

// Wake keyboard backlight if idle-dimmed before committing new brightness,
// then re-enable idle dimming so the configured idle timeout still applies.
_ = suspendFn(client, suspendSel, true, kbID)
let ok = setCommitFn(client, setCommitSel, target, fadeMs, true, kbID)
_ = suspendFn(client, suspendSel, false, kbID)
if !ok {
    fputs("setBrightness failed\n", stderr)
    exit(1)
}

if fadeMs > 0 {
    usleep(UInt32(min(fadeMs, 2000)) * 1000 + 50_000)
} else {
    usleep(50_000)
}
print(String(format: "%.4f", clamp(getFn(client, getSel, kbID))))
