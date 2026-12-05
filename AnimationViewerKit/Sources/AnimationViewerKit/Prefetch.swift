import Foundation

public enum PrefetchPlanner {
    /// The pages of new items worth fetching ahead of time: newest items
    /// first, their pages in order, skipping what is already on the phone,
    /// as many as fit in what is left of `limit` after `used` bytes, and at
    /// most `maxFiles`. Stills and variants wait until they are opened.
    public static func plan(
        items: [FeedItem], isNew: (FeedItem) -> Bool, isSaved: (FeedPage) -> Bool,
        limit: Int64, used: Int64, maxFiles: Int = 100
    ) -> [FeedPage] {
        var budget = limit - used
        guard budget > 0 else { return [] }
        let fresh = items.filter(isNew).sorted {
            $0.created != $1.created ? $0.created > $1.created : $0.id < $1.id
        }
        var chosen: [FeedPage] = []
        for item in fresh {
            for page in item.pages where chosen.count < maxFiles && !isSaved(page) && page.file.bytes <= budget {
                chosen.append(page)
                budget -= page.file.bytes
            }
        }
        return chosen
    }
}
