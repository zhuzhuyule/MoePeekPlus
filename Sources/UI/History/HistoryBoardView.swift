import AppKit
import Defaults
import SwiftUI

/// Light-theme local history board (`NSAppearance(.aqua)` + `.preferredColorScheme(.light)`).
/// Supports keyword search, action filtering, 1-click copy source/result, reopen in popup, delete, clear & pause toggle.
struct HistoryBoardView: View {
    let store: ActionHistoryStore
    let onReopenRecord: (ActionHistoryRecord) -> Void
    let onShowToast: (String) -> Void

    @Default(.historyPaused) private var historyPaused
    @Default(.historyMaxCount) private var historyMaxCount

    @State private var searchQuery: String = ""
    @State private var selectedFilter: PopupActionSlot? = nil
    @State private var showClearConfirmation = false

    private var filtered: [ActionHistoryRecord] {
        store.filteredRecords(query: searchQuery, actionFilter: selectedFilter)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            searchAndFilterBar
            Divider()
            recordsList
        }
        .background(LightThemeTokens.subtleSurface)
        .preferredColorScheme(.light)
        .confirmationDialog(
            "清空全部本地历史记录？",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("全部清空", role: .destructive) {
                store.clearAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作仅删除本地历史 JSON，不可恢复。")
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LightThemeTokens.activePillText)

            Text("历史记录")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LightThemeTokens.textPrimary)

            Text("\(store.records.count) / \(historyMaxCount)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(LightThemeTokens.textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(LightThemeTokens.cardBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1))

            Spacer()

            Toggle(isOn: $historyPaused) {
                HStack(spacing: 4) {
                    Image(systemName: historyPaused ? "pause.circle.fill" : "record.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(historyPaused ? LightThemeTokens.fallbackBannerText : LightThemeTokens.localBadgeText)
                    Text(historyPaused ? "已暂停记录" : "暂停记录")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LightThemeTokens.textPrimary)
                }
            }
            .toggleStyle(.checkbox)

            Button {
                showClearConfirmation = true
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                    Text("清空")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(store.records.isEmpty ? LightThemeTokens.textTertiary : LightThemeTokens.errorText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(store.records.isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(LightThemeTokens.cardBackground)
    }

    private var searchAndFilterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(LightThemeTokens.textTertiary)
                TextField("搜索原文、结果或模型名称…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(LightThemeTokens.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(LightThemeTokens.cardBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )

            HStack(spacing: 6) {
                filterChip(title: "全部", slot: nil)
                ForEach(PopupActionSlot.allCases) { slot in
                    filterChip(title: slot.title, slot: slot)
                }
                Spacer()
                Text("隐私护栏已开启（自动跳过疑似密钥）")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(LightThemeTokens.subtleSurface)
    }

    private func filterChip(title: String, slot: PopupActionSlot?) -> some View {
        let isSelected = selectedFilter == slot
        return Button {
            selectedFilter = slot
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? LightThemeTokens.activePillText : LightThemeTokens.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? LightThemeTokens.activePillBackground : LightThemeTokens.cardBackground)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(isSelected ? LightThemeTokens.activePillBorder : LightThemeTokens.cardBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var recordsList: some View {
        if filtered.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: store.records.isEmpty ? "tray" : "magnifyingglass")
                    .font(.system(size: 28))
                    .foregroundStyle(LightThemeTokens.textTertiary)
                Text(store.records.isEmpty ? "暂无历史记录" : "未找到匹配的记录")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                Text(store.records.isEmpty ? "完成翻译、解释、询问或 OCR 后将自动保存在本地（最多 \(historyMaxCount) 条，FIFO 淘汰，不保存原图）。" : "尝试切换动作筛选或清空搜索关键词。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(filtered) { record in
                        recordCard(record)
                    }
                }
                .padding(14)
            }
        }
    }

    private func recordCard(_ record: ActionHistoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    Image(systemName: record.action.iconSystemName)
                        .font(.system(size: 10, weight: .semibold))
                    Text(record.action.title)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(LightThemeTokens.activePillText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(LightThemeTokens.activePillBackground, in: Capsule())

                HStack(spacing: 3) {
                    Image(systemName: record.sourceKind.iconSystemName)
                        .font(.system(size: 9.5))
                    Text(record.sourceKind.displayLabel)
                        .font(.system(size: 10.5))
                }
                .foregroundStyle(LightThemeTokens.textSecondary)

                if let model = record.modelLabel, !model.isEmpty {
                    Text(model)
                        .font(.system(size: 10.5))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Text(record.createdAt, style: .relative)
                    .font(.system(size: 10.5))
                    .foregroundStyle(LightThemeTokens.textTertiary)
            }

            if !record.sourceText.isEmpty {
                Text(record.sourceText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LightThemeTokens.textPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !record.resultText.isEmpty, record.resultText != record.sourceText {
                Text(record.resultText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(LightThemeTokens.textSecondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            HStack(spacing: 8) {
                actionButton(title: "回看", icon: "arrow.uturn.backward.circle") {
                    onReopenRecord(record)
                }

                if !record.sourceText.isEmpty {
                    actionButton(title: "复制原文", icon: "doc.on.doc") {
                        copyText(record.sourceText, toast: String(localized: "已复制原文"))
                    }
                }

                if !record.resultText.isEmpty {
                    actionButton(title: "复制结果", icon: "doc.on.clipboard") {
                        copyText(record.resultText, toast: String(localized: "已复制结果"))
                    }
                }

                Spacer()

                Button {
                    store.delete(id: record.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(LightThemeTokens.textTertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "删除此条记录"))
            }
        }
        .padding(10)
        .lightCardSurface(cornerRadius: 8)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(count: 2) {
            onReopenRecord(record)
        }
    }

    private func actionButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(LightThemeTokens.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(LightThemeTokens.subtleSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(LightThemeTokens.cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func copyText(_ text: String, toast: String) {
        ClipboardWriteCoordinator.suppressNextChange(matching: text)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        onShowToast(toast)
    }
}
