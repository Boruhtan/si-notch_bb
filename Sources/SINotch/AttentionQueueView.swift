import SwiftUI
import SINotchCore

struct AttentionQueueView: View {
    @ObservedObject var model: AppModel
    @State private var failedRexTarget: String?

    var body: some View {
        let queue = model.visibleAttentionQueue
        let items = model.attentionItems(in: queue)
        VStack(spacing: 0) {
            if let group = model.attentionGroup { groupFilter(group) }
            if !items.isEmpty || queue.count == 0 {
                AttentionSessionBrowser(model: model, items: items)
            }
            if !queue.rex.isEmpty || !queue.ssh.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(queue.rexWaiting, content: rexCard)
                        ForEach(queue.ssh, content: sshCard)
                        ForEach(queue.rexErrors, content: rexCard)
                    }.padding(.horizontal, 16)
                }
                .frame(maxHeight: items.isEmpty ? .infinity : 68)
            }
        }
        .accessibilityIdentifier("attention-queue")
        .id(model.attentionGroup)
    }

    private func groupFilter(_ group: AgentGroupID) -> some View {
        HStack(spacing: 10) {
            Label(model.groupName(group), systemImage: "line.3.horizontal.decrease")
                .font(.system(size: 11, weight: .medium)).lineLimit(1)
                .accessibilityIdentifier("attention-group-filter-" + group.key)
            Spacer(minLength: 8)
            Button(L10n.tr("attention.allGroups")) { model.selectAttention() }
                .buttonStyle(NotchActionButtonStyle())
                .accessibilityIdentifier("attention-clear-group")
        }.padding(.horizontal, 20).frame(height: 34)
    }

    private func rexCard(_ item: RexAttentionItem) -> some View {
        let status: AgentStatus = item.state == .blocked ? .waiting : .failed
        let name = item.provider.flatMap(HarnessKind.init(rawValue:))?.displayName
        return HStack(spacing: 8) {
            Image(systemName: status.symbol).foregroundStyle(status.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(name.map { "Rex · " + $0 } ?? "Rex")
                    .font(.system(size: 12, weight: .medium))
                let detail = failedRexTarget == item.id ? "attention.rexUnavailable" :
                    item.state == .blocked ? "attention.rexBlocked" : "attention.rexError"
                Text(L10n.tr(detail)).font(.system(size: 10)).foregroundStyle(NotchDesign.secondary)
            }
            Spacer(minLength: 8)
            Button(L10n.tr("attention.rexOpen")) {
                guard let rex = RexTerminal.installed() else { failedRexTarget = item.id; return }
                rex.focus(item.block) { success in failedRexTarget = success ? nil : item.id }
            }
            .buttonStyle(NotchActionButtonStyle())
            .accessibilityIdentifier("attention-rex-open-" + item.id)
        }
        .padding(13).background(status.tint.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
        .accessibilityElement(children: .contain).accessibilityIdentifier("attention-rex-" + item.id)
    }

    private func sshCard(_ connection: AttentionSSHItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "network").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(connection.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(L10n.tr("remote.sshState", connection.state.label))
                    .font(.system(size: 10)).foregroundStyle(NotchDesign.secondary)
            }
            Spacer(minLength: 8)
            if let open = model.openRemoteConnections {
                Button(L10n.tr("attention.sshSettings"), action: open)
                    .buttonStyle(NotchActionButtonStyle())
                    .accessibilityIdentifier("attention-ssh-settings-" + connection.id.uuidString)
            }
        }.padding(13).background(.orange.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
            .accessibilityElement(children: .contain).accessibilityIdentifier("attention-ssh-" + connection.id.uuidString)
    }
}

private struct AttentionSessionBrowser: View {
    @ObservedObject var model: AppModel
    let items: [AttentionItem]

    var body: some View {
        let index = items.firstIndex { $0.id == model.selectedAttention } ?? 0
        let wide = model.expandedPanelWidth >= 570 && items.count > 1
        if items.isEmpty {
            Label(L10n.tr("attention.empty"), systemImage: "checkmark.circle")
                .font(.system(size: 12)).foregroundStyle(NotchDesign.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let item = items[index]
            HStack(alignment: .top, spacing: 14) {
                if wide {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(items) { row in
                                    rowButton(row, selected: row.id == item.id).id(row.id)
                                }
                            }
                        }
                        .onChange(of: item.id, initial: true) { _, id in proxy.scrollTo(id) }
                    }
                    .frame(width: floor(model.expandedPanelWidth * 0.31))
                }
                VStack(alignment: .leading, spacing: 8) {
                    header(item, index: index, compact: !wide && items.count > 1)
                    if let request = item.request {
                        AgentInteractionView(model: model, request: request, providerName: content(item).providerName,
                            canOpenAgent: canJump(item), openAgent: { model.jump(item.session) })
                            .id(item.id)
                    } else if let expired = item.expired {
                        VStack(alignment: .leading, spacing: 12) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 10) {
                                    ForEach(expired.questions) { question in
                                        Text(question.title).font(.system(size: 13, weight: .semibold))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Text(L10n.tr("attention.expired", content(item).providerName))
                                        .font(.system(size: 11)).foregroundStyle(NotchDesign.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if canJump(item) {
                                Button(L10n.tr("interaction.openAgent", content(item).providerName)) { model.jump(item.session) }
                                    .buttonStyle(NotchActionButtonStyle(prominent: true, size: .large))
                            }
                        }.padding(12).background(NotchDesign.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .id(item.id)
                    } else {
                        ScrollView {
                            SessionCard(session: item.session, model: model, attention: item.source)
                        }.id(item.id)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
            .onChange(of: items.map(\.id), initial: true) { old, new in
                guard !new.isEmpty, !new.contains(where: { $0 == model.selectedAttention }) else { return }
                let previous = old.firstIndex { $0 == model.selectedAttention } ?? 0
                model.selectedAttention = new[min(previous, new.count - 1)]
            }
        }
    }

    private func content(_ item: AttentionItem) -> SessionCardContent {
        SessionCardContent(session: item.session, displayTitle: model.displayTitle(item.session))
    }

    private func canJump(_ item: AttentionItem) -> Bool {
        model.navigationAction(for: item.session).title != nil
    }

    private func rowButton(_ item: AttentionItem, selected: Bool) -> some View {
        let info = content(item)
        let tint = item.status.tint
        return Button { model.selectAttention(item.id) } label: {
            HStack(spacing: 8) {
                ProviderGlyph(provider: info.providerID, size: 19).frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.primaryTitle).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    HStack(spacing: 4) {
                        Image(systemName: item.status.symbol).foregroundStyle(selected ? tint : NotchDesign.muted)
                        Text(item.request?.questions.first?.title ?? item.expired?.questions.first?.title ??
                             info.toolActivity?.detail ?? item.status.label)
                            .foregroundStyle(selected ? NotchDesign.secondary : NotchDesign.muted).lineLimit(1)
                    }.font(.system(size: 10))
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9).frame(height: 48)
            .background(selected ? NotchDesign.surface : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(tint).frame(width: 2, height: 23) }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("attention-row-" + (item.request?.id ?? item.session.id))
    }

    private func header(_ item: AttentionItem, index: Int, compact: Bool) -> some View {
        let info = content(item)
        return HStack(spacing: 8) {
            if compact {
                Menu {
                    ForEach(Array(items.enumerated()), id: \.element.id) { position, other in
                        Button { model.selectAttention(other.id) } label: {
                            Text("\(position + 1)  \(content(other).primaryTitle) · \(other.status.label)")
                        }
                    }
                } label: { Image(systemName: "list.bullet") }
                    .menuStyle(.borderlessButton).fixedSize().help(L10n.tr("Внимание"))
            } else if items.count == 1 { ProviderBadge(provider: info.providerID) }
            VStack(alignment: .leading, spacing: 3) {
                Text(info.primaryTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                HStack(spacing: 5) {
                    Text(item.source.profileName).lineLimit(1)
                    if item.source.group != nil {
                        Text(item.source.machineName).lineLimit(1)
                    }
                    if compact || model.expandedPanelWidth < 510 {
                        Text(info.shortID).fontDesign(.monospaced).lineLimit(1).help(item.session.id)
                    }
                    if model.expandedPanelWidth >= 510 {
                        SessionTraits(model: model, session: item.session, info: info)
                    }
                }.font(.system(size: 10)).foregroundStyle(NotchDesign.muted)
            }.help(info.primaryTitle + " · " + item.session.id)
            Spacer(minLength: 0)
            if items.count > 1 {
                HStack(spacing: 4) {
                    arrow(-1, index: index)
                    Text("\(index + 1) / \(items.count)").monospacedDigit().font(.system(size: 11, weight: .medium)).foregroundStyle(NotchDesign.secondary)
                    arrow(1, index: index)
                }.fixedSize()
            }
        }.padding(.horizontal, 2)
    }

    private func arrow(_ step: Int, index: Int) -> some View {
        Button { model.selectAttention(items[index + step].id) } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 10, weight: .semibold)).frame(width: 23, height: 23)
                .background(.white.opacity(0.07), in: Circle())
        }.buttonStyle(.plain).disabled(!items.indices.contains(index + step))
            .accessibilityLabel(L10n.tr(step < 0 ? "attention.previous" : "attention.next"))
    }
}
