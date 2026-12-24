import HelpCore
import SwiftUI

/// The Help sidebar: topics in their groups, or — while the search field has text — the topics
/// that match, each with the sections that matched and a snippet.
struct HelpSidebar: View {
  let library: HelpLibrary
  let query: String
  @Binding var selection: HelpSelection?

  private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

  var body: some View {
    let hits = isSearching ? library.search.search(query) : []
    List(selection: $selection) {
      if isSearching {
        searchResults(hits)
      } else {
        ForEach(library.groups) { group in
          Section(group.title) {
            ForEach(group.topics) { topic in
              Label(topic.title, systemImage: HelpOutline.symbol(for: topic.id))
                .tag(HelpSelection(topicID: topic.id))
            }
          }
        }
      }
    }
    .overlay {
      if isSearching && hits.isEmpty {
        ContentUnavailableView.search(text: query)
      }
    }
  }

  private func searchResults(_ hits: [HelpSearchHit]) -> some View {
    ForEach(hits) { hit in
      Section(hit.topicTitle) {
        ForEach(hit.sections) { match in
          VStack(alignment: .leading, spacing: 2) {
            Text(match.sectionTitle ?? hit.topicTitle)
              .font(.callout.weight(.medium))
            Text(match.snippet)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
          .padding(.vertical, 2)
          .tag(HelpSelection(topicID: hit.topicID, sectionID: match.sectionID))
        }
      }
    }
  }
}
