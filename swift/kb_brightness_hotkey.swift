import Cocoa
import Carbon.HIToolbox

let helperPath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".local/bin/kb-brightness").path
let configURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/kb-brightness/config.json")
let spawnQueue = DispatchQueue(label: "com.bves.kb-brightness-hotkey.spawn")
let stateQueue = DispatchQueue(label: "com.bves.kb-brightness-hotkey.state")

var keysOnlyWake = false
var idleDimSeconds: TimeInterval = 5.0
var lastKeyPress = Date()
var isKeysOnlyDimmed = false
var savedBrightness: Double = 0.5
var pendingSuppressWork: DispatchWorkItem?

func runHelper(_ args: [String], capture: Bool = false) -> String? {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: helperPath)
    task.arguments = args
    let pipe = Pipe()
    task.standardOutput = capture ? pipe : FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    do {
        try task.run()
        task.waitUntilExit()
        if capture {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    } catch {
        fputs("kb-brightness-hotkey: failed to run \(helperPath) \(args): \(error)\n", stderr)
    }
    return nil
}

func trigger(_ arg: String) {
    spawnQueue.async {
        if let out = runHelper([arg], capture: true), let val = Double(out), val > 0.001 {
            stateQueue.async {
                savedBrightness = val
                isKeysOnlyDimmed = false
                lastKeyPress = Date()
            }
        }
    }
}

func refreshConfigAndIdleState() {
    var enabled = false
    if let data = try? Data(contentsOf: configURL),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let flag = obj["keys_only_wake"] as? Bool {
        enabled = flag
    }

    stateQueue.async {
        keysOnlyWake = enabled
        guard enabled else {
            isKeysOnlyDimmed = false
            return
        }

        if let raw = runHelper(["status"], capture: true),
           let data = raw.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let idle = obj["idle_dim_time"] as? Double, idle > 0 {
                idleDimSeconds = idle
            }
            if let cur = obj["brightness"] as? Double, cur > 0.001, !isKeysOnlyDimmed {
                savedBrightness = cur
            }
        }

        if !isKeysOnlyDimmed && Date().timeIntervalSince(lastKeyPress) >= idleDimSeconds {
            isKeysOnlyDimmed = true
            spawnQueue.async {
                _ = runHelper(["set", "0.0", "800"])
            }
        }
    }
}

func handleUserKeyActivity() {
    stateQueue.async {
        lastKeyPress = Date()
        guard keysOnlyWake, isKeysOnlyDimmed else { return }
        isKeysOnlyDimmed = false
        let target = savedBrightness > 0.001 ? savedBrightness : 0.5
        spawnQueue.async {
            _ = runHelper(["set", String(format: "%.4f", target)])
        }
    }
}

func handlePointerActivity() {
    stateQueue.async {
        guard keysOnlyWake else { return }
        if isKeysOnlyDimmed || Date().timeIntervalSince(lastKeyPress) >= idleDimSeconds {
            isKeysOnlyDimmed = true
            pendingSuppressWork?.cancel()
            let work = DispatchWorkItem {
                stateQueue.async {
                    guard keysOnlyWake, isKeysOnlyDimmed else { return }
                    spawnQueue.async {
                        _ = runHelper(["set", "0.0"])
                    }
                }
            }
            pendingSuppressWork = work
            stateQueue.asyncAfter(deadline: .now() + 0.02, execute: work)
        }
    }
}

var activeTap: CFMachPort?

let callback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = activeTap {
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
                if !isRepeat { trigger("down") }
                return nil
            } else if keyCode == Int64(kVK_F2) {
                if !isRepeat { trigger("up") }
                return nil
            }
        }
        handleUserKeyActivity()
        return Unmanaged.passUnretained(event)
    }

    if type.rawValue == 14 {
        if let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8 {
            if hasCmdOnly {
                let data1 = nsEvent.data1
                let keyCode = (data1 & 0xFFFF_0000) >> 16
                let keyState = (data1 & 0x0000_FF00) >> 8
                let isRepeat = (data1 & 0x0000_0001) != 0
                if keyCode == 3 {
                    if keyState == 0x0A && !isRepeat { trigger("down") }
                    return nil
                } else if keyCode == 2 {
                    if keyState == 0x0A && !isRepeat { trigger("up") }
                    return nil
                }
            }
        }
        return Unmanaged.passUnretained(event)
    }

    if type == .mouseMoved || type == .leftMouseDown || type == .rightMouseDown
        || type == .otherMouseDown || type == .scrollWheel {
        handlePointerActivity()
    }

    return Unmanaged.passUnretained(event)
}

let mask = CGEventMask(
    (1 << CGEventType.keyDown.rawValue)
    | (1 << 14)
    | (1 << CGEventType.mouseMoved.rawValue)
    | (1 << CGEventType.leftMouseDown.rawValue)
    | (1 << CGEventType.rightMouseDown.rawValue)
    | (1 << CGEventType.otherMouseDown.rawValue)
    | (1 << CGEventType.scrollWheel.rawValue)
)

let configTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
configTimer.schedule(deadline: .now() + 0.25, repeating: 0.25)
configTimer.setEventHandler {
    refreshConfigAndIdleState()
}
configTimer.resume()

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
        activeTap = tap
        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        fputs("kb-brightness-hotkey: CGEventTap active (Cmd+F1 = down, Cmd+F2 = up)\n", stderr)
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
