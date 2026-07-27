import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2, let targetPid = Int32(CommandLine.arguments[1]) else {
    exit(2)
}

let windows = CGWindowListCopyWindowInfo(
    [.optionOnScreenOnly, .excludeDesktopElements],
    kCGNullWindowID
) as! [[String: Any]]
for window in windows {
    let owner = String(describing: window[kCGWindowOwnerName as String] ?? "")
    let ownerPid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
    if owner == "Godot", ownerPid == targetPid {
        print(window[kCGWindowNumber as String] ?? "")
        exit(0)
    }
}
exit(1)
