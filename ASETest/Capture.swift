import UIKit

/// One saved shot: the frame, when it was taken, and Claude's answer.
struct Capture: Identifiable {
    let id = UUID()
    let image: UIImage
    let date: Date
    let answer: String
}

/// A day's worth of captures, for the foldered History list.
struct HistoryGroup: Identifiable {
    let id: Date          // start of day
    let label: String     // "Today", "Yesterday", or a date
    let items: [Capture]
}
