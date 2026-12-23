import AppKit
import SwiftUI

/// Bundled MingCute vectors; compatibility keys preserve existing semantic icon choices.
/// Keep this mapping in sync with scripts/mingcute-icons.json.
enum MingCute {
    static let assets: [String: String] = [
        "magnifyingglass": "MingCute-search",
        "xmark": "MingCute-close",
        "xmark.circle.fill": "MingCute-filled-close_circle",
        "checkmark": "MingCute-check",
        "checklist": "MingCute-list_check",
        "list-check-3": "MingCute-list_check_3",
        "pin": "MingCute-pin",
        "tag": "MingCute-tag",
        "pin.fill": "MingCute-filled-pin",
        "chevron.left": "MingCute-left",
        "chevron.right": "MingCute-right",
        "chevron.down": "MingCute-down",
        "ellipsis.vertical": "MingCute-more_2",
        "plus": "MingCute-add",
        "add-square": "MingCute-add_square",
        "add-circle-dash": "MingCute-add_circle_dash",
        "attachment": "MingCute-attachment",
        "at": "MingCute-at",
        "trash": "MingCute-delete_2",
        "delete-3": "MingCute-delete_3",
        "arrow.clockwise": "MingCute-refresh_1",
        "arrow.counterclockwise": "MingCute-custom-reset",
        "corner-up-left": "MingCute-corner_up_left",
        "corner-up-right": "MingCute-corner_up_right",
        "arrow.up": "MingCute-arrow_up",
        "arrow.down": "MingCute-arrow_down",
        "arrow.left": "MingCute-arrow_left",
        "arrow.right": "MingCute-arrow_right",
        "arrow.left.to.line": "MingCute-arrow_to_left",
        "arrow.right.to.line": "MingCute-arrow_to_right",
        "return": "MingCute-corner_down_left",
        "delete.left": "MingCute-delete_back",
        "shift": "MingCute-large_arrow_up",
        "control": "MingCute-up",
        "option": "MingCute-custom-option",
        "arrow.up.right": "MingCute-arrow_right_up",
        "arrow.down.to.line": "MingCute-download",
        "arrow.left.arrow.right": "MingCute-transfer",
        "share_forward": "MingCute-share_forward",
        "line.2.horizontal": "MingCute-custom-menu-2-lines",
        "rectangle": "MingCute-rectangle",
        "square": "MingCute-square",
        "round": "MingCute-round",
        "line": "MingCute-line",
        "pencil": "MingCute-edit",
        "screenshot-pencil": "MingCute-pencil",
        "mark-pen": "MingCute-mark_pen",
        "text-area": "MingCute-text_area",
        "numbers-09-sort-ascending": "MingCute-numbers_09_sort_ascending",
        "mosaic": "MingCute-custom-mosaic",
        "focus": "MingCute-custom-focus",
        "image-upscale": "MingCute-custom-image-upscale",
        "scan-text": "MingCute-custom-scan-text",
        "edit-3": "MingCute-edit_3",
        "stop.fill": "MingCute-filled-stop",
        "photo": "MingCute-pic",
        "text.document": "MingCute-document_2",
        "doc": "MingCute-file",
        "doc.on.clipboard": "MingCute-clipboard",
        "note.text": "MingCute-notebook",
        "folder": "MingCute-folder",
        "folder.open": "MingCute-folder_open",
        "folder.search": "MingCute-custom-folder-search",
        "copy": "MingCute-copy_2",
        "paste": "MingCute-paste",
        "package": "MingCute-package_2",
        "text.cursor": "MingCute-cursor_text",
        "text-2": "MingCute-text_2",
        "text.token": "MingCute-braces",
        "hashtag": "MingCute-hashtag",
        "list-ordered": "MingCute-list_ordered",
        "bold": "MingCute-bold",
        "italic": "MingCute-italic",
        "underline": "MingCute-underline",
        "strikethrough": "MingCute-strikethrough",
        "format.clear": "MingCute-eraser",
        "minus.rectangle": "MingCute-minus_square",
        "eye.slash": "MingCute-eye_close",
        "forbid": "MingCute-forbid_circle",
        "octagon.exclamationmark": "MingCute-alert_octagon",
        "eraser": "MingCute-eraser",
        "fullscreen.exit": "MingCute-fullscreen_exit_2",
        "link": "MingCute-link",
        "globe": "MingCute-earth",
        "social-x": "MingCute-social_x",
        "brain": "MingCute-brain",
        "sparkles": "MingCute-sparkles",
        "calendar": "MingCute-calendar",
        "message": "MingCute-message_1",
        "bubble.left": "MingCute-chat_2",
        "terminal": "MingCute-terminal",
        "map": "MingCute-map",
        "car.fill": "MingCute-filled-car",
        "person.crop.circle": "MingCute-user_4",
        "square.stack.3d.up": "MingCute-layers",
        "album-2": "MingCute-album_2",
        "puzzlepiece.extension": "MingCute-plugin_2",
        "gearshape": "MingCute-settings_3",
        "keyboard": "MingCute-keyboard",
        "command": "MingCute-command",
        "cursor_3": "MingCute-cursor_3",
        "hand.draw": "MingCute-hand_finger",
        "info.circle": "MingCute-information",
        "star": "MingCute-star",
        "star.fill": "MingCute-filled-star",
        "app.badge": "MingCute-classify_add_2",
        "equal.square": "MingCute-counter_2",
        "bookmark": "MingCute-bookmark",
        "warning": "MingCute-warning",
        "tool": "MingCute-tool",
        "video": "MingCute-video",
        "power": "MingCute-power",
        "web": "MingCute-web",
        "layout_4_line": "MingCute-layout_4",
        "eyedropper": "MingCute-color_picker",
        "arrow.left.and.right": "MingCute-transfer_horizontal",
        "arrow.up.and.down": "MingCute-transfer_vertical",
        "arrow.up.left.and.arrow.down.right": "MingCute-fullscreen_2",
        "arrow.up.left.and.arrow.down.right.square": "MingCute-fullscreen",
        "arrow.up.to.line": "MingCute-arrow_to_up",
        "arrow_to_down": "MingCute-arrow_to_down",
        "arrow.uturn.backward": "MingCute-back_2",
        "bolt": "MingCute-flash",
        "book": "MingCute-book_6",
        "bubble.left.and.bubble.right": "MingCute-chat_4",
        "chevron.left.forwardslash.chevron.right": "MingCute-code",
        "cup.and.saucer": "MingCute-teacup",
        "display": "MingCute-display",
        "doc.text": "MingCute-document_2",
        "dock.rectangle": "MingCute-layout_bottom",
        "eject": "MingCute-upload_2",
        "eye": "MingCute-eye_2",
        "folder.badge.minus": "MingCute-folder_minus",
        "gauge.with.dots.needle.67percent": "MingCute-dashboard_2",
        "headphones": "MingCute-headphone",
        "lock": "MingCute-lock",
        "macwindow": "MingCute-web",
        "macwindow.on.rectangle": "MingCute-restore",
        "mic.slash": "MingCute-mic_off",
        "minus.magnifyingglass": "MingCute-zoom_out",
        "moon.fill": "MingCute-moon",
        "moon.haze": "MingCute-moon_fog",
        "moon.stars": "MingCute-moon_stars",
        "music.note": "MingCute-music_2",
        "paintbrush": "MingCute-paint_brush",
        "plus.magnifyingglass": "MingCute-zoom_in",
        "rectangle.3.group": "MingCute-layout_6",
        "rectangle.bottomhalf.filled": "MingCute-custom-tile-bottom-half",
        "rectangle.center.inset.filled": "MingCute-custom-tile-center",
        "rectangle.inset.bottomleading.filled": "MingCute-custom-tile-bottom-left",
        "rectangle.inset.bottomtrailing.filled": "MingCute-custom-tile-bottom-right",
        "rectangle.inset.filled": "MingCute-custom-tile-almost-max",
        "rectangle.inset.topleading.filled": "MingCute-custom-tile-top-left",
        "rectangle.inset.toptrailing.filled": "MingCute-custom-tile-top-right",
        "rectangle.leadingthird.inset.filled": "MingCute-custom-tile-left-third",
        "rectangle.lefthalf.filled": "MingCute-custom-tile-left-half",
        "rectangle.lefthalf.inset.filled": "MingCute-custom-tile-left-three-fourths",
        "rectangle.on.rectangle.angled": "MingCute-restore",
        "rectangle.righthalf.filled": "MingCute-custom-tile-right-half",
        "rectangle.righthalf.inset.filled": "MingCute-custom-tile-right-three-fourths",
        "rectangle.split.3x1": "MingCute-columns_3",
        "rectangle.split.3x1.fill": "MingCute-custom-tile-center-wide",
        "rectangle.stack.badge.minus": "MingCute-close_square",
        "rectangle.tophalf.filled": "MingCute-custom-tile-top-half",
        "rectangle.trailingthird.inset.filled": "MingCute-custom-tile-right-third",
        "sparkles.tv": "MingCute-tv_1",
        "square.grid.2x2": "MingCute-grid_2",
        "square.grid.3x3": "MingCute-grid",
        "squares.leading.rectangle": "MingCute-layout_left",
        "sun.max": "MingCute-sun",
        "tray.full": "MingCute-inbox",
        "waveform": "MingCute-voice",
    ]

    static func hasSymbol(_ symbol: String) -> Bool {
        assets[symbol] != nil
    }

    static func resolvedSymbol(_ symbol: String, fallback: String) -> String {
        hasSymbol(symbol) ? symbol : fallback
    }

    static func image(_ symbol: String, size: CGFloat = 16, canvas: CGFloat? = nil) -> NSImage {
        guard let asset = assets[symbol], let image = NSImage(named: asset)?.copy() as? NSImage else {
            preconditionFailure("Missing MingCute icon: \(symbol)")
        }
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        guard let canvas, canvas > size else { return image }
        // Menus size their clickable label to the image itself, so a padded canvas is what
        // gives the glyph a full-size hit area instead of only the strokes.
        let inset = (canvas - size) / 2
        let boxed = NSImage(size: NSSize(width: canvas, height: canvas), flipped: false) { _ in
            image.draw(in: NSRect(x: inset, y: inset, width: size, height: size))
            return true
        }
        boxed.isTemplate = true
        return boxed
    }
}

extension Image {
    init(mingCute symbol: String, size: CGFloat = 16) {
        self.init(nsImage: MingCute.image(symbol, size: size))
        self = self.renderingMode(.template)
    }
}
