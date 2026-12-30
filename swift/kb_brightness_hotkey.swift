import Cocoa
import Carbon.HIToolbox
import ObjectiveC.runtime

// MARK: - In-process CoreBrightness (zero subprocess overhead)

final class BrightnessEngine {
    typealias GetFloatFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    typealias GetDoubleFn = @convention(c) (AnyObject, Selector, UInt64) -> Double
    typealias SetBrightnessCommitFn = @convention(c) (AnyObject, Selector, Float, Int32, Bool, UInt64) -> Bool
    typealias SetBoolFn = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool

    private let client: AnyObject
    private let kbID: UInt64
    private let getSel = NSSelectorFromString("brightnessForKeyboard:")
    private let setCommitSel = NSSelectorFromString("setBrightness:fadeSpeed:commit:forKeyboard:")
    private let suspendSel = NSSelectorFromString("suspendIdleDimming:forKeyboard:")
    private let idleDimSel = NSSelectorFromString("idleDimTimeForKeyboard:")

    private let getFn: GetFloatFn
    private let setCommitFn: SetBrightnessCommitFn
    private let suspendFn: SetBoolFn
    private let idleDimFn: GetDoubleFn

    init?() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let cls: AnyClass = NSClassFromString("KeyboardBrightnessClient")
        else { return nil }

        let obj = (cls as! NSObject.Type).init()
        let copyIDsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        let ids = obj.perform(copyIDsSel)?.takeRetainedValue() as? [NSNumber] ?? []
        self.kbID = ids.first?.uint64Value ?? 1
        self.client = obj

        guard let gImp = class_getMethodImplementation(cls, getSel),
              let sImp = class_getMethodImplementation(cls, setCommitSel),
              let uImp = class_getMethodImplementation(cls, suspendSel),
              let iImp = class_getMethodImplementation(cls, idleDimSel)
        else { return nil }

        self.getFn = unsafeBitCast(gImp, to: GetFloatFn.self)
        self.setCommitFn = unsafeBitCast(sImp, to: SetBrightnessCommitFn.self)
        self.suspendFn = unsafeBitCast(uImp, to: SetBoolFn.self)
        self.idleDimFn = unsafeBitCast(iImp, to: GetDoubleFn.self)
    }

    func get() -> Float {
        min(1.0, max(0.0, getFn(client, getSel, kbID)))
    }

    func idleDimTime() -> TimeInterval {
        let t = idleDimFn(client, idleDimSel, kbID)
        return t > 0 ? t : 3.0
    }

    func set(_ value: Float, fadeMs: Int32 = 0, keepIdleSuspended: Bool = false) {
        let clamped = min(1.0, max(0.0, value))
        _ = suspendFn(client, suspendSel, true, kbID)
        _ = setCommitFn(client, setCommitSel, clamped, fadeMs, true, kbID)
        if !keepIdleSuspended {
            _ = suspendFn(client, suspendSel, false, kbID)
        }
    }

    func setIdleSuspended(_ suspended: Bool) {
        _ = suspendFn(client, suspendSel, suspended, kbID)
    }
}

final class Daemon {
    static let shared = Daemon()
    let engine: BrightnessEngine
    let configURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/kb-brightness/config.json")
    let stateQueue = DispatchQueue(label: "com.bves.kb-brightness-hotkey.state")

    var stepSize: Float = 0.005
    var keysOnlyWake = false
    var isKeysOnlyDimmed = false
    var savedBrightness: Float = 0.005
    var idleTimerWork: DispatchWorkItem?
    var configWatcher: DispatchSourceFileSystemObject?
    var configDirWatcher: DispatchSourceFileSystemObject?
    var activeTap: CFMachPort?

    private init() {
        guard let eng = BrightnessEngine() else {
            fputs("kb-brightness-hotkey: Failed to initialize CoreBrightness\n", stderr)
            exit(1)
        }
        self.engine = eng
        let initial = eng.get()
        if initial > 0.001 {
            self.savedBrightness = initial
        }
    }
}

func loadConfig() {
    let d = Daemon.shared
    var nextStep: Float = 0.005
    var nextKeysOnly = false
    if let data = try? Data(contentsOf: d.configURL),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        if let s = obj["step"] as? NSNumber, s.floatValue > 0, s.floatValue <= 1.0 {
            nextStep = s.floatValue
        }
        if let k = obj["keys_only_wake"] as? Bool {
            nextKeysOnly = k
        }
    }

    d.stateQueue.async {
        d.stepSize = nextStep
        let changed = (d.keysOnlyWake != nextKeysOnly)
        d.keysOnlyWake = nextKeysOnly
        if changed {
            d.engine.setIdleSuspended(nextKeysOnly)
            if !nextKeysOnly {
                d.idleTimerWork?.cancel()
                d.idleTimerWork = nil
                d.isKeysOnlyDimmed = false
            } else {
                scheduleIdleFadeLocked()
            }
        }
    }
}

func startConfigWatcher() {
    let d = Daemon.shared
    d.configWatcher?.cancel()
    d.configWatcher = nil

    let fd = open(d.configURL.path, O_EVTONLY)
    if fd >= 0 {
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename],
            queue: DispatchQueue.global(qos: .utility)
        )
        src.setEventHandler {
            loadConfig()
            if src.data.contains(.delete) || src.data.contains(.rename) {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.1) {
                    startConfigWatcher()
                }
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        d.configWatcher = src
    } else {
        let dirFD = open(d.configURL.deletingLastPathComponent().path, O_EVTONLY)
        if dirFD >= 0 && d.configDirWatcher == nil {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: dirFD,
                eventMask: .write,
                queue: DispatchQueue.global(qos: .utility)
            )
            src.setEventHandler {
                if FileManager.default.fileExists(atPath: d.configURL.path) {
                    loadConfig()
                    startConfigWatcher()
                }
            }
            src.setCancelHandler { close(dirFD) }
            src.resume()
            d.configDirWatcher = src
        }
    }
}

// MARK: - One-shot idle fade (zero CPU when dimmed)

func scheduleIdleFadeLocked() {
    let d = Daemon.shared
    d.idleTimerWork?.cancel()
    guard d.keysOnlyWake else { return }

    let timeout = d.engine.idleDimTime()
    let work = DispatchWorkItem {
        guard d.keysOnlyWake, !d.isKeysOnlyDimmed else { return }
        let cur = d.engine.get()
        if cur > 0.001 {
            d.savedBrightness = cur
        }
        d.isKeysOnlyDimmed = true
        d.engine.set(0.0, fadeMs: 800, keepIdleSuspended: true)
    }
    d.idleTimerWork = work
    d.stateQueue.asyncAfter(deadline: .now() + timeout, execute: work)
}

func adjustBrightness(deltaSign: Float) {
    let d = Daemon.shared
    d.stateQueue.async {
        let base = d.isKeysOnlyDimmed ? d.savedBrightness : d.engine.get()
        let next = min(1.0, max(0.0, base + deltaSign * d.stepSize))
        d.isKeysOnlyDimmed = false
        if next > 0.001 {
            d.savedBrightness = next
        }
        d.engine.set(next, fadeMs: 0, keepIdleSuspended: d.keysOnlyWake)
        scheduleIdleFadeLocked()
    }
}

func handleKeyActivity() {
    let d = Daemon.shared
    d.stateQueue.async {
        guard d.keysOnlyWake else { return }
        if d.isKeysOnlyDimmed {
            d.isKeysOnlyDimmed = false
            let target = d.savedBrightness > 0.001 ? d.savedBrightness : 0.005
            d.engine.set(target, fadeMs: 0, keepIdleSuspended: true)
        }
        scheduleIdleFadeLocked()
    }
}

// MARK: - CGEventTap (keyDown + NSSystemDefined only — no mouseMoved!)

let callback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = Daemon.shared.activeTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        return Unmanaged.passUnretained(event)
    }

    let flags = event.flags
    let hasCmdOnly = flags.contains(.maskCommand)
        && !flags.contains(.maskControl)
        && !flags.contains(.maskAlternate)

    if type == .keyDown {
        if hasCmdOnly {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if keyCode == Int64(kVK_F1) {
                if !isRepeat { adjustBrightness(deltaSign: -1) }
                return nil
            } else if keyCode == Int64(kVK_F2) {
                if !isRepeat { adjustBrightness(deltaSign: 1) }
                return nil
            }
        }
        handleKeyActivity()
        return Unmanaged.passUnretained(event)
    }

    if type.rawValue == 14, hasCmdOnly,
       let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8 {
        let data1 = nsEvent.data1
        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let keyState = (data1 & 0x0000_FF00) >> 8
        let isRepeat = (data1 & 0x0000_0001) != 0
        if keyCode == 3 {
            if keyState == 0x0A && !isRepeat { adjustBrightness(deltaSign: -1) }
            return nil
        } else if keyCode == 2 {
            if keyState == 0x0A && !isRepeat { adjustBrightness(deltaSign: 1) }
            return nil
        }
    }

    return Unmanaged.passUnretained(event)
}

loadConfig()
startConfigWatcher()

let mask = CGEventMask((1 << CGEventType.keyDown.rawValue) | (1 << 14))

var loggedMissingPerm = false
while true {
    if let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .defaultTap,
        eventsOfInterest: mask,
        callback: callback,
        userInfo: nil
    ) {
        Daemon.shared.activeTap = tap
        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        fputs("kb-brightness-hotkey: CGEventTap active (zero-poll mode)\n", stderr)
        CFRunLoopRun()
        break
    } else {
        if !loggedMissingPerm {
            fputs("kb-brightness-hotkey: Waiting for Accessibility permission (System Settings -> Privacy & Security -> Accessibility -> add KB Brightness Hotkey.app)\n", stderr)
            loggedMissingPerm = true
        }
        Thread.sleep(forTimeInterval: 3.0)
    }
}
