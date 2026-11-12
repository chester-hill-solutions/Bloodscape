import Foundation

/// A callback that can be resolved only once, including when its closure reenters resolve.
@MainActor
final class ProbeSingleUseCompletion<Value> {
    private var body: ((Value) -> Void)?

    init(_ body: @escaping (Value) -> Void) { self.body = body }

    @discardableResult
    func resolve(_ value: Value) -> Bool {
        guard let body else { return false }
        self.body = nil
        body(value)
        return true
    }
}
