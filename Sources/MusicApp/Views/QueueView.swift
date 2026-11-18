import SwiftUI

/// The play queue of this app's own player. Reordering uses
/// player_queues/move_item (verified live on MA 2.10.12): SwiftUI's
/// onMove gives from/to offsets, which we translate into pos_shift steps.
///
/// The row is a separate view on purpose: with the row inline, the body
/// expression grew complex enough that the Swift compiler failed with
/// "failed to produce diagnostic for expression" (CI, Xcode 26.3).
struct QueueView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(state.queueItems) { item in
                    QueueRow(item: item, isCurrent: item.queueItemID == state.queue.currentQueueItemID)
                }
                .onMove { from, to in
                    Task { await move(from: from, to: to) }
                }
                .onDelete { offsets in
                    Task { await delete(at: offsets) }
                }
            }
            .navigationTitle("キュー")
            .task { await state.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("閉じる") { dismiss() }
                }
                EditButton()
                Button("全消去", role: .destructive) {
                    Task {
                        if let pid = state.ownPlayer?.id {
                            try? await state.ma.clearQueue(queueID: pid)
                            await state.refresh()
                        }
                    }
                }
            }
            .refreshable { await state.refresh() }
        }
    }

    private func move(from: IndexSet, to: Int) async {
        guard let pid = state.ownPlayer?.id, let src = from.first else { return }
        let item = state.queueItems[src]
        // SwiftUI destination semantics: moving down lands at to-1.
        let dest = to > src ? to - 1 : to
        let shift = dest - src
        guard shift != 0 else { return }
        try? await state.ma.moveQueueItem(queueID: pid, queueItemID: item.queueItemID, posShift: shift)
        await state.refresh()
    }

    private func delete(at offsets: IndexSet) async {
        guard let pid = state.ownPlayer?.id else { return }
        for idx in offsets {
            try? await state.ma.deleteQueueItem(queueID: pid, queueItemID: state.queueItems[idx].queueItemID)
        }
        await state.refresh()
    }
}

private struct QueueRow: View {
    let item: MAQueueItem
    let isCurrent: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name).lineLimit(1)
                        .fontWeight(isCurrent ? .bold : .regular)
                    if isCurrent {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption).foregroundStyle(.blue)
                    }
                }
                HStack(spacing: 6) {
                    if !item.artists.isEmpty {
                        Text(item.artists).lineLimit(1)
                    }
                    if item.duration > 0 {
                        Text(formatDuration(item.duration))
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
        }
    }
}
