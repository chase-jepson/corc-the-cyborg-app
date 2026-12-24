import HelpCore
import SwiftUI

/// One Help topic, drawn natively from its parsed blocks. Scrolls to `sectionID` when a search
/// result picks a section; a link to another topic (`git.md`) calls `openTopic`.
struct HelpTopicView: View {
  let topic: HelpLibraryTopic
  let sectionID: String?
  let openTopic: (String) -> Void

  /// Comfortable reading width for body text.
  private static let readingWidth: CGFloat = 680

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Text(topic.title)
            .font(.largeTitle.weight(.semibold))
            .padding(.bottom, 2)
          ForEach(topic.document.sections) { section in
            VStack(alignment: .leading, spacing: 12) {
              ForEach(Array(section.blocks.enumerated()), id: \.offset) { _, block in
                HelpBlockView(block: block)
              }
            }
            .id(section.id)
          }
        }
        .frame(maxWidth: Self.readingWidth, alignment: .leading)
        .padding(.horizontal, 32)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .onAppear { scroll(proxy) }
      .onChange(of: sectionID) { scroll(proxy) }
    }
    .environment(\.openURL, OpenURLAction { url in
      guard let id = HelpLibrary.topicID(forLink: url.relativeString) else { return .systemAction }
      openTopic(id)
      return .handled
    })
  }

  private func scroll(_ proxy: ScrollViewProxy) {
    guard let sectionID else { return }
    proxy.scrollTo(sectionID, anchor: .top)
  }
}
