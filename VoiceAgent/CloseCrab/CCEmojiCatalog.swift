import Foundation

nonisolated enum CCEmojiCatalog {
    struct Category {
        let title: String
        var sections: [Section]
    }

    struct Section {
        let title: String
        var items: [String]
    }

    static func categories(supportsNew: (String) -> Bool) -> [Category] {
        var groups: [Category] = []
        for row in data.split(separator: "\n") {
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
            let category = String(fields[0]), title = String(fields[1])
            if groups.last?.title != category {
                groups.append(Category(title: category, sections: []))
            }
            let i = groups.count - 1
            if groups[i].sections.last?.title != title {
                groups[i].sections.append(Section(title: title, items: []))
            }
            let j = groups[i].sections.count - 1
            for field in fields.dropFirst(2) {
                if field.hasPrefix("+") {
                    let emoji = String(field.dropFirst())
                    if supportsNew(emoji) { groups[i].sections[j].items.append(emoji) }
                } else {
                    groups[i].sections[j].items.append(String(field))
                }
            }
        }
        return groups
    }
}
