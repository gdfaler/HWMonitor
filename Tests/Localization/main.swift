import Foundation
import SwiftParser
import SwiftSyntax

// HWMonitor keeps both languages at the call site. Parse Swift so multiline
// strings, nested calls, escaped quotes and comments do not confuse the check.
final class TranslationCheck: SyntaxVisitor {
    var checked = 0
    var errors = 0
    private let source: SourceLocationConverter

    init(path: String, tree: SourceFileSyntax) {
        source = SourceLocationConverter(fileName: path, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ call: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text == "tr" else {
            return .visitChildren
        }
        let location = call.startLocation(converter: source)
        func error(_ message: String) {
            errors += 1
            print("\(location.file):\(location.line): error: \(message)")
        }
        checked += 1
        let pair = call.arguments.compactMap { $0.expression.as(StringLiteralExprSyntax.self) }
        guard call.arguments.count == 2, pair.count == 2 else {
            error("Expected tr with English and Russian string literals")
            return .visitChildren
        }
        if pair.contains(where: { $0.segments.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            error("Empty translation")
        }
        func placeholders(_ text: StringLiteralExprSyntax) -> [String] {
            // A ternary can have translated branches ("on"/"off"). Compare
            // the code and allow its literal text and placeholder order to vary.
            text.segments.compactMap { segment -> String? in
                guard let interpolation = segment.as(ExpressionSegmentSyntax.self) else { return nil }
                return interpolation.expressions.tokens(viewMode: .sourceAccurate).map { token in
                    if case .stringSegment = token.tokenKind { return "<text>" }
                    return token.text
                }.joined(separator: " ")
            }.sorted()
        }
        if placeholders(pair[0]) != placeholders(pair[1]) {
            error("English and Russian interpolations differ")
        }
        return .visitChildren
    }
}

var total = 0, errors = 0
for path in CommandLine.arguments.dropFirst() {
    let tree = Parser.parse(source: try String(contentsOfFile: path, encoding: .utf8))
    let check = TranslationCheck(path: path, tree: tree)
    check.walk(tree)
    total += check.checked
    errors += check.errors
}
guard total > 0, errors == 0 else {
    print("Localization failed: \(errors) error(s) across \(total) calls")
    exit(1)
}
print("OK: \(total) English/Russian translation pairs")
