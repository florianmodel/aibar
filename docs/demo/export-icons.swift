// Exports the Dock app icons used by demo.html into ./icons (not committed: they are Apple's).
// swiftc export-icons.swift -o /tmp/export-icons && /tmp/export-icons icons
import Cocoa
let out = CommandLine.arguments[1]
let apps: [(String, String)] = [
 ("finder","/System/Library/CoreServices/Finder.app"),("safari","/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"),
 ("mail","/System/Applications/Mail.app"),("messages","/System/Applications/Messages.app"),
 ("calendar","/System/Applications/Calendar.app"),("notes","/System/Applications/Notes.app"),
 ("music","/System/Applications/Music.app"),("terminal","/System/Applications/Utilities/Terminal.app"),
 ("settings","/System/Applications/System Settings.app"),("claude","/Applications/Claude.app"),
 ("chatgpt","/Applications/ChatGPT.app"),("folder","/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericFolderIcon.icns"),
 ("trash","/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/TrashIcon.icns")]
for (n, p) in apps {
  guard FileManager.default.fileExists(atPath: p) else { print("missing", n); continue }
  let img = p.hasSuffix(".icns") ? NSImage(contentsOfFile: p)! : NSWorkspace.shared.icon(forFile: p)
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  img.draw(in: NSRect(x: 0, y: 0, width: 256, height: 256)); NSGraphicsContext.restoreGraphicsState()
  try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(n).png"))
}
