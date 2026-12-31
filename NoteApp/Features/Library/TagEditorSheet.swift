import SwiftUI

/// Reusable tag management sheet (#17 页面与笔记本标签系统) for assigning `#高数 #错题 #期末` tags.
public struct TagEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let title: String
    public let initialTags: [String]
    public let suggestedPool: [String]
    public let onSave: ([String]) -> Void

    @State private var tags: [String]
    @State private var draftTag: String = ""

    private static let builtInSuggestions = ["高数", "英语", "错题", "重点", "期末", "背诵", "讲义", "草稿"]

    public init(
        title: String,
        initialTags: [String],
        suggestedPool: [String] = [],
        onSave: @escaping ([String]) -> Void
    ) {
        self.title = title
        self.initialTags = initialTags
        self.suggestedPool = suggestedPool
        self.onSave = onSave
        _tags = State(initialValue: initialTags)
    }

    private var allSuggestions: [String] {
        var seen = Set<String>()
        return (suggestedPool + Self.builtInSuggestions).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("新增标签") {
                    HStack(spacing: 10) {
                        Text("#")
                            .font(.headline)
                            .foregroundStyle(Color.accentColor)
                        TextField("输入新标签名称，如：高数", text: $draftTag)
                            .onSubmit {
                                appendDraftTag()
                            }
                        Button("添加") {
                            appendDraftTag()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(cleanedTag(draftTag).isEmpty)
                    }
                }

                Section("已添加标签 (\(tags.count))") {
                    if tags.isEmpty {
                        Text("暂未添加标签，可在上方输入或点击下方常用标签。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], spacing: 8) {
                            ForEach(tags, id: \.self) { tag in
                                HStack(spacing: 4) {
                                    Text("#\(tag)")
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Button {
                                        tags.removeAll { $0 == tag }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.accentColor, in: Capsule())
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("常用 / 已有标签快捷点选") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                        ForEach(allSuggestions, id: \.self) { suggestion in
                            let selected = tags.contains(suggestion)
                            Button {
                                if selected {
                                    tags.removeAll { $0 == suggestion }
                                } else {
                                    tags.append(suggestion)
                                }
                            } label: {
                                Text("#\(suggestion)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(selected ? .white : .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity)
                                    .background(
                                        Capsule()
                                            .fill(selected ? Color.accentColor : Color.secondary.opacity(0.14))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("管理标签 · \(title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(tags)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .adaptiveSheetFrame(idealWidth: 460, idealHeight: 460)
    }

    private func cleanedTag(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
            .replacingOccurrences(of: ",", with: "")
    }

    private func appendDraftTag() {
        let clean = cleanedTag(draftTag)
        guard !clean.isEmpty else { return }
        if !tags.contains(clean) {
            tags.append(clean)
        }
        draftTag = ""
    }
}
