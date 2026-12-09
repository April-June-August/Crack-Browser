import Foundation

/// Evaluates one tab's script. The completion runs on the main queue with the
/// page's value or an error message, possibly before this call returns (a
/// closed page fails at once).
typealias CrackScriptJavaScriptEvaluator = (_ javascript: String,
                                            _ completion: @escaping (_ value: Any?, _ error: String?) -> Void) -> Void

/// `execute javascript` for one receiver. Kept free of AppKit and CEF so a
/// test can drive it through real Apple events against the shipped dictionary.
///
/// Cocoa Scripting calls the tab's handler once per receiver. For `every tab`
/// it calls the next receiver only after the previous suspension has been
/// resumed, so each suspended handler is resumed exactly once. Cocoa then
/// returns the gathered results as a list (a missing value inside it for an
/// undefined result, no result for zero receivers) and stops at the first
/// receiver that reports an error. Crack.sdef therefore declares the result
/// as text or a list of text: with `text` alone that list cannot be converted
/// and Cocoa raises, which Chromium turns into a crash.
@MainActor
enum CrackScriptJavaScript {
    static func execute(_ command: NSScriptCommand, evaluator: () -> CrackScriptJavaScriptEvaluator?) -> Any? {
        guard let javascript = command.evaluatedArguments?["javascript"] as? String else {
            fail(command, "Missing JavaScript source.", number: -1701); return nil
        }
        guard let evaluate = evaluator() else {
            fail(command, "The tab does not have a live page.", number: -1728); return nil
        }
        let evaluation = Evaluation(command)
        evaluate(javascript) { value, error in
            MainActor.assumeIsolated { evaluation.complete(value: value, error: error) }
        }
        return evaluation.handlerResult()
    }

    fileprivate static func fail(_ command: NSScriptCommand, _ message: String, number: Int) {
        command.scriptErrorNumber = number
        command.scriptErrorString = message
    }
}

@MainActor
private final class Evaluation {
    private enum State { case evaluating, completedInHandler(String?), suspended, finished }
    private let command: NSScriptCommand
    private var state = State.evaluating

    init(_ command: NSScriptCommand) { self.command = command }

    /// Runs after the evaluator returns. A completion that has already run
    /// supplies the handler's own return value: resuming a command from inside
    /// its handler makes Cocoa call the handler again for the same receiver,
    /// recursing until the stack overflows.
    func handlerResult() -> Any? {
        if case .completedInHandler(let result) = state {
            state = .finished
            return result
        }
        state = .suspended
        command.suspendExecution()
        return nil
    }

    func complete(value: Any?, error: String?) {
        switch state {
        case .evaluating:
            state = .completedInHandler(result(value: value, error: error))
        case .suspended:
            state = .finished
            // May synchronously call the handler for the next receiver.
            command.resumeExecution(withResult: result(value: value, error: error))
        case .completedInHandler, .finished:
            return
        }
    }

    private func result(value: Any?, error: String?) -> String? {
        if let error {
            CrackScriptJavaScript.fail(command, error, number: -10000)
            return nil
        }
        if let text = value as? String { return text }
        guard let value else { return nil }
        // Each receiver's result must be text (or nothing). Returning NSNumber
        // or a collection makes Cocoa raise during Apple event conversion.
        do {
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
            return String(data: data, encoding: .utf8)
        } catch {
            CrackScriptJavaScript.fail(command, "JavaScript result cannot be represented as text", number: -1700)
            return nil
        }
    }
}
