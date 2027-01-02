import SwiftUI

/// The notices that have to travel with what the app bundles. KataGo's
/// networks and the code ported from its source are both MIT-style, and
/// both carry the same condition: the copyright notice and the permission
/// notice go with every copy. The networks are 84 MB of this app, so this
/// screen is not a courtesy.
///
/// The text is a file read at display time rather than a string in here,
/// so that what ships is the licence as written — and `Text(verbatim:)`
/// keeps it out of the string catalogue, because a translated licence is
/// not the licence. Only the two words of chrome around it are localized.
struct LicencesView: View {
    private static let text: String = {
        guard let url = Bundle.main.url(forResource: "Licences", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            // The file is in the bundle, so this is unreachable — but a
            // notice that failed to load still has to say where to look.
            return """
                KataGo — https://github.com/lightvector/KataGo
                Networks — https://katagotraining.org/network_license/
                """
        }
        return text
    }()

    var body: some View {
        ScrollView {
            Text(verbatim: Self.text)
                .font(.footnote)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
    }
}
