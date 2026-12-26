import SwiftUI

struct AboutView: View {
    static let size = CGSize(width: 320, height: 264)
    static let source = URL(string: "https://github.com/stackoverworld/m8-write")!
    private static let site = URL(string: "https://write.moiseencov.com")!
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            LivingIcon(size: 84).padding(.top, 10)
            Text("M8 Write").font(.system(size: 22, weight: .semibold)).padding(.top, 18)
            Text("Version \(Updater.version) (\(Self.build))").foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 4)
            Text("Free and open source under the MIT License").font(.callout).foregroundStyle(.secondary).padding(.top, 14)
            HStack(spacing: 10) {
                Button("Website") { openURL(Self.site) }
                Button("GitHub") { openURL(Self.source) }
            }
            .buttonStyle(.glass)
            .padding(.top, 18)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .background(alignment: .top) {
            Theme.ink
                .opacity(0.26)
                .mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
                .frame(height: 200)
                .ignoresSafeArea()
        }
    }
}
