import SwiftUI
import Theme

struct DSAIMetadataDivider: View {
    let height: CGFloat
    var body: some View {
        Rectangle().fill(ThemeColor("borderPrimary"))
            .frame(width: ChatCardTokens.dividerHeight, height: height)
    }
}
