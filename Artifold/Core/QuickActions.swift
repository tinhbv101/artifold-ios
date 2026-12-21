import Foundation
import UserNotifications

enum QuickAction: String, CaseIterable {
    case approve = "APPROVE"
    case requestChanges = "REQUEST_CHANGES"
    case markDone = "MARK_DONE"
}

struct QuickPush: Equatable {
    let pageId: String
    let round: Int?
    let card: String?

    init(pageId: String, round: Int?, card: String?) {
        self.pageId = pageId
        self.round = round
        self.card = card
    }

    init?(_ info: [AnyHashable: Any]) {
        guard let id = info["page_id"] as? String, !id.isEmpty else { return nil }
        let kind = info["kind"] as? String
        let round = (info["round"] as? Int).flatMap { $0 > 0 && kind == "review_request" ? $0 : nil }
        let card = (info["card"] as? String).flatMap { !$0.isEmpty && (kind == "assign" || kind == "due") ? $0 : nil }
        guard round != nil || card != nil else { return nil }
        self.init(pageId: id, round: round, card: card)
    }
}

func quickCategories() -> Set<UNNotificationCategory> {
    let approve = UNNotificationAction(identifier: QuickAction.approve.rawValue, title: "Approve", options: [.authenticationRequired])
    let changes = UNTextInputNotificationAction(identifier: QuickAction.requestChanges.rawValue, title: "Request changes",
                                                options: [.authenticationRequired], textInputButtonTitle: "Send",
                                                textInputPlaceholder: "What needs changing?")
    let done = UNNotificationAction(identifier: QuickAction.markDone.rawValue, title: "Mark done", options: [.authenticationRequired])
    return [
        UNNotificationCategory(identifier: "REVIEW_REQUEST", actions: [approve, changes], intentIdentifiers: []),
        UNNotificationCategory(identifier: "TASK", actions: [done], intentIdentifiers: []),
    ]
}

extension APIClient {
    static let quickActionTimeout: TimeInterval = 20

    func decideReview(pageId: String, round: Int, decision: String, note: String) async throws {
        _ = try await fetch("POST", "/pages/\(seg(pageId))/review/rounds/\(round)/decide",
                            json: ["decision": decision, "note": note.trimmingCharacters(in: .whitespacesAndNewlines)],
                            timeout: Self.quickActionTimeout)
    }

    func markCardDone(pageId: String, card: String) async throws {
        _ = try await fetch("POST", "/pages/\(seg(pageId))/tasks/cards/\(seg(card))/done", timeout: Self.quickActionTimeout)
    }
}

@MainActor
func quickActionResult(api: APIClient, actionIdentifier: String, userInfo: [AnyHashable: Any], note: String?) async -> String? {
    guard let action = QuickAction(rawValue: actionIdentifier), let push = QuickPush(userInfo) else { return nil }
    do {
        switch (action, push.round, push.card) {
        case let (.approve, round?, _):
            try await api.decideReview(pageId: push.pageId, round: round, decision: "approved", note: note ?? "")
        case let (.requestChanges, round?, _):
            try await api.decideReview(pageId: push.pageId, round: round, decision: "changes", note: note ?? "")
        case let (.markDone, _, card?):
            try await api.markCardDone(pageId: push.pageId, card: card)
        default:
            return nil
        }
        return quickResultText(action, error: nil)
    } catch {
        return quickResultText(action, error: error)
    }
}

func quickResultText(_ action: QuickAction, error: Error?) -> String {
    guard let error else {
        switch action {
        case .approve: return "Approved."
        case .requestChanges: return "Changes requested."
        case .markDone: return "Marked as done."
        }
    }
    switch (error as? APIError, action) {
    case (.unauthorized, _): return "Your session has ended. Open Artifold to sign in again."
    case (.server(400, _), .requestChanges): return "Add a note saying what needs changing."
    case (.server(409, _), .markDone): return "This board has no done column."
    case (.server(409, _), _): return "This review request is no longer current."
    case (.server(403, _), _): return "You can't do this on this page."
    case (.server(404, _), _): return "This item no longer exists."
    case let (.server(status, _), _): return "Something went wrong (\(status)). Try again from the app."
    default:
        return error is URLError ? "Couldn't reach the server. Try again from the app." : "Something went wrong. Try again from the app."
    }
}
