import SwiftUI

struct DSSettingsPageTemplate<Content: View>: View {
    let tab: SettingsTab
    var action: SettingsPageIconAction?
    @ViewBuilder var content: () -> Content

    var body: some View {
        SettingsPageScaffold(tab: tab, iconAction: action) {
            DSSettingsBody(content: content)
        }
    }
}

struct DSSettingsSubpageTemplate<Content: View>: View {
    let title: String
    let back: () -> Void
    var action: SettingsPageIconAction?
    @ViewBuilder var content: () -> Content

    var body: some View {
        SettingsPageScaffold(iconAction: action) {
            SettingsSubpageHeader(title: title, onBack: back)
        } content: {
            DSSettingsBody(content: content)
        }
    }
}

private struct DSSettingsBody<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        SettingsPageScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.sectionGap, content: content)
                .frame(maxWidth: DSSizing.readingWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
}

struct DSModuleHeroBlock<Icon: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var icon: () -> Icon
    var body: some View {
        VStack(spacing: DSSpacing.xs) {
            icon().frame(width: DSSizing.heroIcon, height: DSSizing.heroIcon)
            DSLabel(title).dsTextStyle(.heroTitle, alignment: .center)
            DSLabel(subtitle).dsTextStyle(.subheadline, color: DSColor.Text.secondary, alignment: .center)
        }.frame(maxWidth: .infinity)
    }
}
