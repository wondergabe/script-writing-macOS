import CryptoKit
import ScriptCore
import SwiftUI

/// What the writer has told the format check to leave alone.
enum FormatChoices {
    static var off: Set<FormatRule> {
        get { Set((UserDefaults.standard.stringArray(forKey: "formatChecksOff") ?? []).compactMap(FormatRule.init)) }
        set { UserDefaults.standard.set(newValue.map(\.rawValue).sorted(), forKey: "formatChecksOff") }
    }

    private static var ignored: [String] {
        get { UserDefaults.standard.stringArray(forKey: "formatIgnored") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "formatIgnored") }
    }

    /// The same words with the same problem stay ignored wherever they move. Only a fingerprint is kept, not the text.
    private static func mark(_ issue: FormatIssue) -> String {
        SHA256.hash(data: Data("\(issue.rule.rawValue)|\(issue.excerpt)".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func ignore(_ issue: FormatIssue) { if !ignored.contains(mark(issue)) { ignored.append(mark(issue)) } }
    static func restore(_ issues: [FormatIssue]) { let marks = Set(issues.map(mark)); ignored.removeAll(where: marks.contains) }

    static func split(_ issues: [FormatIssue]) -> (shown: [FormatIssue], ignored: [FormatIssue]) {
        let marks = Set(ignored)
        guard !marks.isEmpty else { return (issues, []) }
        return (issues.filter { !marks.contains(mark($0)) }, issues.filter { marks.contains(mark($0)) })
    }
}

/// Everything that isn't in standard format, grouped by what is wrong, with the reason and the fix.
struct FormatPanel: View {
    @ObservedObject var model: ScriptModel
    @State private var height: CGFloat = 200

    private struct Group: Identifiable {
        var rule: FormatRule
        var issues: [FormatIssue]
        var id: String { rule.rawValue }
        var certain: Int { issues.filter { $0.isCertain && $0.fix != nil }.count }
    }

    private func groups(_ issues: [FormatIssue]) -> [Group] {
        var order: [FormatRule] = [], found: [FormatRule: [FormatIssue]] = [:]
        for i in issues {
            if found[i.rule] == nil { order.append(i.rule) }
            found[i.rule, default: []].append(i)
        }
        return order.map { Group(rule: $0, issues: found[$0]!) }
    }

    var body: some View {
        let mistakes = groups(model.issues.filter { !$0.isSuggestion }), ideas = groups(model.issues.filter(\.isSuggestion))
        let certain = (mistakes + ideas).reduce(0) { $0 + $1.certain }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Format").font(.headline)
                Spacer()
                if certain > 1 {
                    Button("Fix \(certain) at Once") { model.editor?.fixAll() }.help("Fix everything that has only one right answer. Undo puts it all back.")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            if model.issues.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle").font(.title).foregroundStyle(.green)
                    Text("Everything is in standard format").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 28)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        section("To Fix", mistakes)
                        section("Suggestions", ideas)
                    }
                    .padding(.bottom, 10)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
                .frame(height: min(430, height))
            }
            if !model.ignored.isEmpty || !model.checksOff.isEmpty {
                Divider()
                HStack(spacing: 14) {
                    if !model.ignored.isEmpty {
                        Button("Show \(model.ignored.count) Ignored") { FormatChoices.restore(model.ignored); model.editor?.updateSummary() }
                    }
                    if !model.checksOff.isEmpty {
                        Menu("\(model.checksOff.count) \(model.checksOff.count == 1 ? "Check" : "Checks") Off") {
                            ForEach(model.checksOff, id: \.self) { rule in Button("Turn On “\(rule.title)”") { set(rule, off: false) } }
                        }
                        .fixedSize()
                    }
                }
                .buttonStyle(.link).menuStyle(.borderlessButton).font(.callout)
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .frame(width: 430)
    }

    private func set(_ rule: FormatRule, off: Bool) {
        if off { FormatChoices.off.insert(rule) } else { FormatChoices.off.remove(rule) }
        model.editor?.updateSummary()
    }

    @ViewBuilder private func section(_ title: String, _ list: [Group]) -> some View {
        if !list.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 14)
            ForEach(list) { group in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.rule.title).font(.callout.weight(.semibold))
                        Text(group.rule.reason).font(.caption).foregroundStyle(.secondary).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if group.certain > 1 { Button("Fix \(group.certain)") { model.editor?.fixAll { $0.rule == group.rule } }.controlSize(.small) }
                    Menu {
                        Button("Stop Checking for This") { set(group.rule, off: true) }
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options for \(group.rule.title)")
                }
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
                ForEach(group.issues) { IssueRow(issue: $0, model: model) }
            }
        }
    }
}

private struct IssueRow: View {
    let issue: FormatIssue
    @ObservedObject var model: ScriptModel
    @State private var hovering = false

    private var label: String {
        if issue.title != issue.rule.title { return issue.excerpt.isEmpty ? issue.title : "\(issue.title)  \(issue.excerpt)" }
        return issue.excerpt.isEmpty ? "Blank" : issue.excerpt
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { model.editor?.text.show(element: issue.elements.lowerBound) } label: {
                Text(label.replacingOccurrences(of: "\n", with: " ")).font(.callout).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Go to this line")
            if !issue.excerpt.isEmpty {
                Button { FormatChoices.ignore(issue); model.editor?.updateSummary() } label: { Image(systemName: "xmark").imageScale(.small).frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).opacity(hovering ? 1 : 0.35).help("Ignore this one").accessibilityLabel("Ignore")
            }
            if issue.fix != nil { Button(issue.action) { model.editor?.fix(issue) }.controlSize(.small) }
        }
        .frame(height: 30)
        .padding(.horizontal, 8)
        .background(.primary.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .padding(.horizontal, 8).padding(.vertical, 2)
        .onHover { hovering = $0 }
    }
}
