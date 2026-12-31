import SwiftUI

func adaptive(_ light: Int, _ dark: Int) -> Color {
  Color(
    nsColor: NSColor(name: nil) { appearance in
      let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: 1)
    })
}
let ink = adaptive(0x116B59, 0x69D9BB)
let canvas = adaptive(0xFEFEFC, 0x1D1F21)
let rail = adaptive(0xF1F3F0, 0x181A1B)
let panel = adaptive(0xF8F9F7, 0x212425)
let line = Color.primary.opacity(0.105)
let pine = Color(red: 0.055, green: 0.39, blue: 0.325)

struct Primary: ButtonStyle {
  @Environment(\.isEnabled) var enabled
  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
      .padding(.horizontal, 13).frame(height: 33)
      .background(
        pine.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 9)
      )
      .opacity(enabled ? 1 : 0.48)
  }
}
struct Glyph: View {
  let symbol: String
  let help: String
  let action: () -> Void
  @State private var hover = false
  init(_ symbol: String, _ help: String, action: @escaping () -> Void) {
    self.symbol = symbol
    self.help = help
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(
        width: 28, height: 28
      )
      .background(.primary.opacity(hover ? 0.075 : 0), in: RoundedRectangle(cornerRadius: 7))
      .contentShape(Rectangle())
    }.buttonStyle(.plain).help(help).accessibilityLabel(help).onHover { hover = $0 }
  }
}
struct Caption: View {
  var text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1.1)
      .foregroundStyle(.secondary)
  }
}
struct Mark: View {
  var body: some View {
    Image(systemName: "door.garage.closed").font(.system(size: 19, weight: .medium))
      .foregroundStyle(.white)
      .frame(width: 34, height: 34).background(
        pine.gradient, in: RoundedRectangle(cornerRadius: 10))
  }
}
struct Badge: View {
  var turn: Turn
  var color: Color {
    switch turn.label.lowercased() {
    case "pr merged", "done", "finished": .purple
    case "needs approval", "blocked", "check receipt", "failed", "expired": .orange
    case "running", "pr open", "working", "approved": ink
    default: .secondary
    }
  }
  var body: some View {
    HStack(spacing: 5) {
      Circle().fill(color).frame(width: 6, height: 6)
      Text(turn.label).lineLimit(1).font(.system(size: 11, weight: .medium))
    }.foregroundStyle(color).fixedSize()
  }
}

struct Workspace: View {
  @EnvironmentObject var store: Store
  var body: some View {
    HStack(spacing: 0) {
      Sidebar().frame(width: 258).background(rail)
      line.frame(width: 1)
      VStack(spacing: 0) {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            if store.available {
              Text(store.project.displayName).font(.caption).foregroundStyle(.secondary)
            }
            Text(store.available ? store.project.thread.title : "Workspace")
              .font(.system(size: 14, weight: .semibold))
          }.lineLimit(1)
          Spacer()
          if let target = store.library.projects.lazy.compactMap({ p in
            p.threads.first(where: {
              $0.turns.last?.state == "approval" && $0.id != store.project.thread.id
            }).map { (p.id, $0.id) }
          }).first {
            Button("Review Codex approval") {
              store.choose(target.0)
              store.open(target.1)
            }.foregroundStyle(.orange)
          }
          if store.busy || store.syncing { ProgressView().controlSize(.small) }
          Glyph("arrow.clockwise", "Refresh Garage   ⌘R") { store.refresh(discover: true) }
          Glyph("sidebar.right", "Project memory and details") { store.inspector.toggle() }
        }.padding(.horizontal, 20).frame(height: 60)
        Divider()
        if let message = store.saveError ?? store.error {
          Text(message).font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(.orange.opacity(0.13))
        }
        if store.available {
          Chat().id(store.project.thread.id)
        } else if !store.loaded {
          Spacer()
          ProgressView()
          Spacer()
        } else {
          ContentUnavailableView {
            Label("Create your first project", systemImage: "folder.badge.plus")
          } description: {
            Text(
              store.scan.error ?? store.scan.warning
                ?? "Group chats and memory by project. You can choose a folder later.")
          } actions: {
            Button("New project…") { store.projectEditor = .create }.buttonStyle(Primary())
          }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity).background(canvas)
      if store.inspector && store.available {
        line.frame(width: 1)
        Inspector().frame(width: 270).background(panel)
      }
    }.background(canvas).ignoresSafeArea(.container, edges: .top)
      .sheet(item: $store.projectEditor) { ProjectEditor(request: $0).environmentObject(store) }
      .sheet(item: $store.review) { ReviewSheet(review: $0).environmentObject(store) }
      .sheet(item: $store.editing) { NoteEditor(note: $0).environmentObject(store) }
      .sheet(isPresented: $store.connections) { Connections().environmentObject(store) }
      .alert(
        "Decision not confirmed",
        isPresented: Binding(
          get: { store.decisionError != nil }, set: { _ in store.decisionError = nil })
      ) {
        Button("OK") { store.decisionError = nil }
      } message: {
        Text(store.decisionError ?? "")
      }
  }
}

struct Sidebar: View {
  @EnvironmentObject var store: Store
  @State private var expanded = Set<UUID>()
  @State private var collapsed = Set<UUID>()

  private var filtering: Bool { store.filter || !store.search.isEmpty }
  private var groups: [ChatGroup] {
    store.library.projects.compactMap { project in
      let chats = project.threads.filter { t in
        if t.placeholder { return !filtering && project.thread.id == t.id }
        if store.filter && !t.turns.contains(where: { $0.waiting || $0.state == "approval" }) {
          return false
        }
        let term = store.search
        return term.isEmpty || project.displayName.localizedCaseInsensitiveContains(term)
          || t.title.localizedCaseInsensitiveContains(term)
          || t.draft.text.localizedCaseInsensitiveContains(term)
          || t.turns.contains { turn in
            turn.input.localizedCaseInsensitiveContains(term)
              || (turn.result?.localizedCaseInsensitiveContains(term) ?? false)
              || (turn.record?.issue.map { "#\($0)".contains(term) } ?? false)
          }
      }.sorted { $0.updated > $1.updated }
      return filtering && chats.isEmpty ? nil : ChatGroup(project: project, chats: chats)
    }
  }
  private func reveal(_ id: UUID) {
    collapsed.remove(id)
    expanded.insert(id)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        Spacer().frame(width: 70)
        Text(AppIdentity.name).font(.system(size: 15, weight: .bold, design: .rounded))
        Spacer()
        Glyph("folder.badge.plus", "Open folder as a project   ⌘O") {
          store.addFolder(replace: false)
        }
      }.frame(height: 60).padding(.horizontal, 12)
      Button {
        store.newRequest()
      } label: {
        HStack {
          Image(systemName: "square.and.pencil")
          Text("New chat")
          Spacer()
          Text("⌘N").opacity(0.7)
        }
      }.buttonStyle(Primary()).padding(.horizontal, 14).disabled(!store.available)
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Search chats", text: $store.search).textFieldStyle(.plain)
        if !store.search.isEmpty {
          Glyph("xmark.circle.fill", "Clear search") { store.search = "" }
        }
      }.padding(.horizontal, 10).frame(height: 31)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 14).padding(.top, 12)
      HStack(spacing: 4) {
        Caption(store.filter ? "Needs approval" : "Projects")
        Spacer()
        Glyph(
          store.filter
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
          "Filter by pending approval"
        ) {
          store.filter.toggle()
        }.foregroundStyle(store.filter ? ink : .secondary)
      }.padding(.leading, 19).padding(.trailing, 13).padding(.top, 16)
      Button {
        store.projectEditor = .create
      } label: {
        HStack(spacing: 9) {
          Image(systemName: "plus")
          Text("New project")
          Spacer()
          Text("⇧⌘N").font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 9).frame(height: 30).contentShape(Rectangle())
      }.buttonStyle(.plain).foregroundStyle(ink).padding(.horizontal, 12).padding(.bottom, 5)
      ScrollViewReader { scroll in
        ScrollView {
          LazyVStack(spacing: 7) {
            if groups.isEmpty && filtering {
              Text(store.filter ? "No pending decisions" : "No matching chats").font(.callout)
                .foregroundStyle(.secondary).padding(.top, 14)
            }
            ForEach(groups) { group in
              let active =
                group.id == store.library.selected
                || (store.library.selected == nil && group.id == store.library.projects.first?.id)
              let isOpen =
                filtering || (active && !collapsed.contains(group.id))
                || expanded.contains(group.id)
              ProjectGroup(group: group, active: active, expanded: isOpen) {
                if isOpen {
                  expanded.remove(group.id)
                  collapsed.insert(group.id)
                } else {
                  reveal(group.id)
                }
              } reveal: {
                reveal(group.id)
              }
            }
          }.padding(.horizontal, 10).padding(.bottom, 12)
        }.onChange(of: store.library.selected) { _, id in
          if let id { reveal(id) }
        }.onChange(of: store.focus) {
          guard store.available else { return }
          reveal(store.project.id)
          let id = store.project.thread.id
          DispatchQueue.main.async { scroll.scrollTo(id) }
        }
      }
      Divider()
      Button {
        store.connections = true
      } label: {
        HStack(spacing: 9) {
          Image(systemName: "gearshape")
          Text("Settings").fontWeight(.medium)
          Spacer()
          Text("⌘,").font(.caption).foregroundStyle(.secondary)
        }.contentShape(Rectangle()).padding(18)
      }.buttonStyle(.plain)
    }
  }
}

private struct ChatGroup: Identifiable {
  let project: Project
  let chats: [Conversation]
  var id: UUID { project.id }
}

private struct ProjectGroup: View {
  @EnvironmentObject var store: Store
  let group: ChatGroup
  let active: Bool
  let expanded: Bool
  let toggle: () -> Void
  let reveal: () -> Void
  var project: Project { group.project }
  func select() {
    store.choose(group.id)
    reveal()
  }
  @ViewBuilder var actions: some View {
    Button("New chat") {
      select()
      store.newRequest()
    }
    Button("Rename project…") { store.projectEditor = .project(group.id) }
    Button("Choose working folder…") {
      select()
      store.addFolder(replace: true)
    }
  }
  var body: some View {
    VStack(spacing: 3) {
      HStack(spacing: 2) {
        Button(action: toggle) {
          Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .frame(width: 20, height: 35).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.secondary)
          .accessibilityLabel(
            expanded ? "Collapse \(project.displayName)" : "Expand \(project.displayName)"
          )
          .disabled(store.filter || !store.search.isEmpty)
        Button(action: select) {
          HStack(spacing: 9) {
            Image(systemName: active ? "folder.fill" : "folder").font(.system(size: 16))
              .foregroundStyle(active ? ink : .secondary)
            VStack(alignment: .leading, spacing: 2) {
              Text(project.displayName).font(.system(size: 13, weight: .semibold))
              Text(
                project.repo.isEmpty
                  ? (project.path.isEmpty
                    ? "No folder" : URL(fileURLWithPath: project.path).lastPathComponent)
                  : project.repo
              )
              .font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
            }.lineLimit(1)
            Spacer(minLength: 0)
          }.frame(height: 41).contentShape(Rectangle())
        }.buttonStyle(.plain).help(project.path.isEmpty ? project.displayName : project.path)
        Menu {
          actions
        } label: {
          Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: 27, height: 27).accessibilityLabel("Project options")
      }.padding(.trailing, 4).background(
        active ? ink.opacity(0.075) : .clear, in: RoundedRectangle(cornerRadius: 9)
      )
      .contextMenu { actions }
      if expanded {
        LazyVStack(spacing: 1) {
          ForEach(group.chats) { chat in
            ChatRow(
              thread: chat, projectID: group.id, selected: active && project.thread.id == chat.id
            ) {
              select()
              store.open(chat.id)
            }.id(chat.id)
          }
        }.padding(.leading, 12)
      }
    }
  }
}

private struct ChatRow: View {
  @EnvironmentObject var store: Store
  let thread: Conversation
  let projectID: UUID
  let selected: Bool
  let action: () -> Void
  @State private var hovering = false
  @ViewBuilder var actions: some View {
    Button("Rename chat…") { store.projectEditor = .chat(projectID, thread.id) }
    Button("Move to project…") { store.projectEditor = .move(projectID, thread.id) }
      .disabled(!thread.canMove || store.library.projects.count < 2)
  }
  var body: some View {
    HStack(spacing: 0) {
      Button(action: action) {
        VStack(alignment: .leading, spacing: 6) {
          Text(thread.title).font(.system(size: 13, weight: selected ? .medium : .regular))
            .lineLimit(2).multilineTextAlignment(.leading)
          if !thread.placeholder {
            HStack(spacing: 6) {
              if let turn = thread.turns.last {
                Badge(turn: turn)
                if let n = turn.record?.issue {
                  Text("#\(n)").font(.caption).foregroundStyle(.secondary)
                }
              } else {
                Text("Draft").font(.caption).foregroundStyle(ink)
              }
              Spacer(minLength: 0)
              Text(thread.updated, format: .dateTime.month(.abbreviated).day()).font(.caption)
                .foregroundStyle(.secondary)
            }.lineLimit(1)
          }
        }.padding(.leading, 12).padding(.vertical, 9).frame(
          maxWidth: .infinity, alignment: .leading
        )
        .contentShape(Rectangle())
      }.buttonStyle(.plain)
      Menu {
        actions
      } label: {
        Image(systemName: "ellipsis")
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .frame(width: 27, height: 27).opacity(hovering || selected ? 1 : 0)
      .accessibilityLabel("Chat options")
    }.background(
      selected ? ink.opacity(0.13) : .primary.opacity(hovering ? 0.05 : 0),
      in: RoundedRectangle(cornerRadius: 8)
    )
    .contextMenu { actions }.onHover { hovering = $0 }
  }
}
