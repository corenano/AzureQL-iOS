import SwiftUI
import UIKit

/// Lightweight code editor: UITextView with regex-based syntax highlighting
/// for JS/TS/Python/Shell. Used for scripts and config files.
struct CodeEditor: UIViewRepresentable {
    @Binding var text: String
    var language: String = "js"     // js / py / sh / ts / other
    var isEditable: Bool = true
    var fontSize: CGFloat = 13
    /// Bump to present the system find navigator (iOS 16+ find interaction).
    var findToken: Int = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.autocapitalizationType = .none
        tv.autocorrectionType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.isEditable = isEditable
        tv.backgroundColor = .systemBackground
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        tv.alwaysBounceVertical = true
        tv.isFindInteractionEnabled = true
        context.coordinator.textView = tv
        context.coordinator.applyHighlight(to: tv, text: text)
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        if tv.text != text {
            let selected = tv.selectedRange
            context.coordinator.applyHighlight(to: tv, text: text)
            tv.selectedRange = selected
        }
        tv.isEditable = isEditable
        if findToken != context.coordinator.lastFindToken {
            context.coordinator.lastFindToken = findToken
            tv.becomeFirstResponder()
            tv.findInteraction?.presentFindNavigator(showingReplace: false)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeEditor
        weak var textView: UITextView?
        var lastFindToken = 0
        private var highlightWork: DispatchWorkItem?

        init(_ parent: CodeEditor) { self.parent = parent }

        func textViewDidChange(_ tv: UITextView) {
            parent.text = tv.text
            // Debounce highlighting to keep typing smooth on large files.
            highlightWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak tv] in
                guard let self, let tv else { return }
                let selected = tv.selectedRange
                self.applyHighlight(to: tv, text: tv.text)
                tv.selectedRange = selected
            }
            highlightWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }

        func applyHighlight(to tv: UITextView, text: String) {
            let font = UIFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .regular)
            let attr = NSMutableAttributedString(string: text, attributes: [
                .font: font,
                .foregroundColor: UIColor.label,
            ])
            let ns = text as NSString
            let full = NSRange(location: 0, length: ns.length)

            func paint(_ pattern: String, _ color: UIColor, options: NSRegularExpression.Options = []) {
                guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return }
                re.enumerateMatches(in: text, range: full) { m, _, _ in
                    if let r = m?.range { attr.addAttribute(.foregroundColor, value: color, range: r) }
                }
            }

            // Strings
            paint(#""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`"#, .systemOrange)
            // Numbers
            paint(#"\b\d+(?:\.\d+)?\b"#, .systemPurple)
            // Keywords per language
            let keywords: String
            switch parent.language {
            case "py":
                keywords = #"\b(def|class|return|if|elif|else|for|while|import|from|as|with|try|except|finally|raise|lambda|pass|break|continue|and|or|not|in|is|None|True|False|print|async|await|yield|global|nonlocal|del|assert)\b"#
            case "sh":
                keywords = #"\b(if|then|else|elif|fi|for|while|do|done|case|esac|function|return|echo|export|local|source|set|unset|exit|in)\b"#
            default:
                keywords = #"\b(const|let|var|function|return|if|else|for|while|class|extends|new|await|async|import|from|export|default|try|catch|finally|throw|switch|case|break|continue|typeof|instanceof|of|in|this|null|undefined|true|false)\b"#
            }
            paint(keywords, .systemBlue)
            // Comments (painted last so they win)
            if parent.language == "py" || parent.language == "sh" {
                paint(#"#.*$"#, .systemGray, options: [.anchorsMatchLines])
            } else {
                paint(#"//.*$"#, .systemGray, options: [.anchorsMatchLines])
                paint(#"/\*[\s\S]*?\*/"#, .systemGray)
            }
            tv.attributedText = attr
        }
    }
}

func languageForFile(_ filename: String) -> String {
    let lower = filename.lowercased()
    if lower.hasSuffix(".py") { return "py" }
    if lower.hasSuffix(".sh") || lower.hasSuffix(".bash") { return "sh" }
    if lower.hasSuffix(".ts") { return "ts" }
    if lower.hasSuffix(".js") || lower.hasSuffix(".mjs") || lower.hasSuffix(".cjs") { return "js" }
    return "other"
}

/// Local history snapshots for script editing (AzureQL: history compare/restore,
/// draft recovery). Stored per profile+file under Documents/ScriptHistory.
enum ScriptHistory {
    struct Snapshot: Codable, Identifiable {
        var id: String = UUID().uuidString
        var date: Date = Date()
        var content: String = ""
    }

    private static func fileURL(profileID: String, filename: String, path: String) -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("ScriptHistory/\(profileID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = (path + "/" + filename).replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent("\(safe).json")
    }

    static func snapshots(profileID: String, filename: String, path: String) -> [Snapshot] {
        guard let data = try? Data(contentsOf: fileURL(profileID: profileID, filename: filename, path: path)),
              let list = try? JSONDecoder().decode([Snapshot].self, from: data) else { return [] }
        return list.sorted { $0.date > $1.date }
    }

    static func save(profileID: String, filename: String, path: String, content: String) {
        var list = snapshots(profileID: profileID, filename: filename, path: path)
        if list.first?.content == content { return }
        list.insert(Snapshot(content: content), at: 0)
        if list.count > 20 { list = Array(list.prefix(20)) }
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: fileURL(profileID: profileID, filename: filename, path: path))
        }
    }

    // Drafts (unsaved edits) — separate file per script.
    private static func draftURL(profileID: String, filename: String, path: String) -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("ScriptDrafts/\(profileID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = (path + "/" + filename).replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent("\(safe).txt")
    }

    static func draft(profileID: String, filename: String, path: String) -> String? {
        try? String(contentsOf: draftURL(profileID: profileID, filename: filename, path: path), encoding: .utf8)
    }

    static func saveDraft(profileID: String, filename: String, path: String, content: String) {
        try? content.write(to: draftURL(profileID: profileID, filename: filename, path: path), atomically: true, encoding: .utf8)
    }

    static func clearDraft(profileID: String, filename: String, path: String) {
        try? FileManager.default.removeItem(at: draftURL(profileID: profileID, filename: filename, path: path))
    }
}

/// Very small line-based diff for history comparison.
func diffLines(old: String, new: String) -> [(kind: Int, text: String)] {
    // kind: 0 same, 1 removed, 2 added. Simple LCS on lines (capped).
    let a = old.components(separatedBy: .newlines)
    let b = new.components(separatedBy: .newlines)
    if a.count > 800 || b.count > 800 {
        // Fallback for huge files: prefix/suffix trim.
        var i = 0
        while i < min(a.count, b.count) && a[i] == b[i] { i += 1 }
        var j = 0
        while j < min(a.count - i, b.count - i) && a[a.count - 1 - j] == b[b.count - 1 - j] { j += 1 }
        var out: [(Int, String)] = []
        for k in 0..<i { out.append((0, a[k])) }
        for k in i..<(a.count - j) { out.append((1, a[k])) }
        for k in i..<(b.count - j) { out.append((2, b[k])) }
        for k in (a.count - j)..<a.count { out.append((0, a[k])) }
        return out
    }
    let n = a.count, m = b.count
    var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
        for j in stride(from: m - 1, through: 0, by: -1) {
            dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
        }
    }
    var out: [(Int, String)] = []
    var i = 0, j = 0
    while i < n && j < m {
        if a[i] == b[j] { out.append((0, a[i])); i += 1; j += 1 }
        else if dp[i + 1][j] >= dp[i][j + 1] { out.append((1, a[i])); i += 1 }
        else { out.append((2, b[j])); j += 1 }
    }
    while i < n { out.append((1, a[i])); i += 1 }
    while j < m { out.append((2, b[j])); j += 1 }
    return out
}
