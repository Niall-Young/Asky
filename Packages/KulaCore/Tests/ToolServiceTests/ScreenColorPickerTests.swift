import AppKit
import Testing
@testable import ToolService

@MainActor
struct ScreenColorPickerTests {
    @Test func standardHexAndProfileConversion() throws {
        #expect(ToolService.screenColorHex(NSColor(srgbRed: 1, green: 147.0 / 255, blue: 23.0 / 255, alpha: 1)) == "#FF9317")
        #expect(ToolService.screenColorHex(.black) == "#000000")
        #expect(ToolService.screenColorHex(.white) == "#FFFFFF")
        #expect(ToolService.screenColorHex(NSColor(srgbRed: 0.5, green: 0, blue: 1, alpha: 0.2)) == "#8000FF")
        let p3 = NSColor(displayP3Red: 0.6, green: 0.4, blue: 0.2, alpha: 1)
        let srgb = try #require(p3.usingColorSpace(.sRGB))
        #expect(ToolService.screenColorHex(p3) == ToolService.screenColorHex(srgb))
        #expect(ToolService.screenColorHex(p3) != "#996633")
    }

    @Test func copiesPlainTextThatClipboardCanRecognize() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("previous", forType: .string)
        #expect(ToolService.copyScreenColor(NSColor(srgbRed: 1, green: 147.0 / 255, blue: 23.0 / 255, alpha: 1), to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "#FF9317")
        #expect(ClipboardAccess.snapshot(from: pasteboard).text == "#FF9317")
        #expect(ClipboardAccess.snapshot(from: pasteboard).image == nil)
    }

    @Test func cssFormatsAndAlpha() throws {
        let red = try #require(ScreenColor(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)))
        #expect(red.formatted(.rgb) == "rgb(255, 0, 0)")
        #expect(red.formatted(.rgba) == "rgba(255, 0, 0, 1)")
        #expect(red.formatted(.hsl) == "hsl(0, 100%, 50%)")
        #expect(ScreenColor(.black)?.formatted(.hsl) == "hsl(0, 0%, 0%)")
        #expect(ScreenColor(.white)?.formatted(.hsl) == "hsl(0, 0%, 100%)")
        #expect(ScreenColor(red: 130, green: 87, blue: 243).formatted(.hex) == "#8257F3")
        let sample = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 0.2)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var picked: ScreenColor?
        #expect(ToolService.copyScreenColor(sample, format: .hsla, to: pasteboard) { picked = $0 })
        #expect(pasteboard.string(forType: .string) == "hsla(300, 100%, 50%, 0.2)")
        #expect(picked?.formatted(.rgba) == "rgba(255, 0, 255, 0.2)")
    }
}
