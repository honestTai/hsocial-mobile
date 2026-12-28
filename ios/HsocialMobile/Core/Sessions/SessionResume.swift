import Foundation

/// 桌面端 `mobile.resume` 返回的待审批 / 待回答权威引用，用于重连后原位对账。
struct MobileResumeApprovalRef: Decodable, Hashable {
    let id: String
    let status: String?
}

/// 桌面端 `mobile.resume` 只读增量续传响应（由 Ring Buffer + 权威审批状态组成）。
struct MobileResumeResponse: Decodable {
    let epoch: String
    let fromSeq: Int
    let latestSeq: Int
    let approvalsSeq: Int?
    let throughSeq: Int?
    let nextCursor: Int?

    // Older hosts only supply the last event and the stream head.
    var coveredThrough: Int? {
        let last = events.last?["seq"]?.double.flatMap(Int.init(exactly:))
        guard let end = throughSeq ?? nextCursor ?? (hasMore ? last : latestSeq),
              end >= 0, end <= latestSeq, nextCursor == nil || nextCursor == end,
              hasMore ? (end == last && end < latestSeq) : end == latestSeq else { return nil }
        return end
    }

    let hasMore: Bool
    let requiresSnapshot: Bool
    let deleted: Bool?
    let events: [JSONValue]
    let pendingPermissions: [MobileResumeApprovalRef]?
    let pendingQuestions: [MobileResumeApprovalRef]?
    let session: SessionDetail?
    let running: Bool?
}
