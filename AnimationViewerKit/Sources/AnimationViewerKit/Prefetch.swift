import Foundation

public enum PrefetchPlanner {
    /// The new items worth fetching ahead of time, newest first: those not
    /// already on the phone, as many as fit in what is left of `limit` after
    /// `used` bytes, and at most `maxItems`.
    public static func plan(
        items: [FeedItem], isNew: (FeedItem) -> Bool, isSaved: (FeedItem) -> Bool,
        limit: Int64, used: Int64, maxItems: Int = 50
    ) -> [FeedItem] {
        var budget = limit - used
        guard budget > 0 else { return [] }
        let candidates = items.filter { isNew($0) && !isSaved($0) }.sorted {
            $0.created != $1.created ? $0.created > $1.created : $0.id < $1.id
        }
        var chosen: [FeedItem] = []
        for item in candidates where chosen.count < maxItems {
            if item.file.bytes <= budget {
                chosen.append(item)
                budget -= item.file.bytes
            }
        }
        return chosen
    }
}
