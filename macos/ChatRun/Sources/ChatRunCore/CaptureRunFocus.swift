/// Keyboard intent following an explicit clipboard capture. Context validation
/// may complete later; Return never queues a future execution.
public struct CaptureRunFocus {
    public enum Responder { case neutral, run, other }
    public enum ReturnAction: Equatable { case run, blocked, forward }

    public private(set) var isRequested = false

    public init() {}
    public mutating func request() { isRequested = true }
    public mutating func cancel() { isRequested = false }

    public func shouldFocus(responder: Responder, canRun: Bool) -> Bool {
        isRequested && canRun && responder == .neutral
    }

    public func returnAction(responder: Responder, canRun: Bool) -> ReturnAction {
        guard responder == .run || (isRequested && responder == .neutral) else { return .forward }
        return canRun ? .run : .blocked
    }
}
