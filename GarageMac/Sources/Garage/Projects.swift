import SwiftUI

enum ProjectEditorRequest: Identifiable, Hashable {
  case create
  case project(UUID)
  case chat(UUID, UUID)
  case move(UUID, UUID)

  var id: Self { self }
  var title: String {
    switch self {
    case .create: "New project"
    case .project: "Rename project"
    case .chat: "Rename chat"
    case .move: "Move chat"
    }
  }
  var button: String {
    switch self {
    case .create: "Create project"
    case .project, .chat: "Save"
    case .move: "Move chat"
    }
  }
  var source: UUID? {
    switch self {
    case .create: nil
    case .project(let id), .chat(let id, _), .move(let id, _): id
    }
  }
  var chatID: UUID? {
    switch self {
    case .project, .create: nil
    case .chat(_, let id), .move(_, let id): id
    }
  }
}

struct ProjectEditor: View {
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var title = ""
  @State private var folder = ""
  @State private var destination: UUID?
  @FocusState private var typing: Bool
  let request: ProjectEditorRequest

  private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var source: Project? { store.library.projects.first { $0.id == request.source } }
  private var chat: Conversation? { source?.threads.first { $0.id == request.chatID } }
  private var destinations: [Project] { store.library.projects.filter { $0.id != request.source } }
  private var valid: Bool {
    if case .move = request {
      return destinations.contains { $0.id == destination } && chat?.canMove == true
    }
    return !name.isEmpty && !name.contains(where: \.isNewline)
  }
  private func submit() {
    guard valid else { return }
    switch request {
    case .create:
      var project = Project(name: name)
      project.switchTo(store.catalog.preferred)
      store.library.projects.insert(project, at: 0)
      store.choose(project.id)
      if !folder.isEmpty { store.assignFolder(path: folder, projectID: project.id) }
      store.focus = UUID()
    case .project(let id):
      guard let i = store.library.projects.firstIndex(where: { $0.id == id }) else { return }
      store.library.projects[i].alias = name
    case .chat(let id, let thread):
      guard let i = store.library.projects.firstIndex(where: { $0.id == id }),
        let j = store.library.projects[i].threads.firstIndex(where: { $0.id == thread })
      else { return }
      store.library.projects[i].threads[j].customTitle = name
    case .move(let id, let thread):
      guard let destination,
        store.library.moveChat(thread, from: id, to: destination)
      else { return }
      store.choose(destination)
      store.open(thread)
      store.search = ""
      store.filter = false
    }
    dismiss()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 10) {
        Image(systemName: request.chatID == nil ? "folder" : "bubble.left").foregroundStyle(ink)
        Text(request.title)
      }.font(.title2.bold())
      if case .move = request {
        Text(chat?.title ?? "").lineLimit(2).font(.headline)
        Picker("Move to", selection: $destination) {
          ForEach(destinations) { project in
            Text(project.displayName).tag(Optional(project.id))
          }
        }
        Text(
          "The draft and history move together. Attached memory, earlier-turn selections and branch continuation will be cleared. Previous handoffs keep their original text."
        )
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else {
        TextField(request.chatID == nil ? "Project name" : "Chat name", text: $title)
          .textFieldStyle(.roundedBorder).controlSize(.large).focused($typing)
        if request == .create {
          VStack(alignment: .leading, spacing: 9) {
            Caption("Working folder")
            HStack {
              Button {
                if let path = store.chooseFolder(useDefault: true) { folder = path }
              } label: {
                Label(folder.isEmpty ? "Choose folder…" : folder, systemImage: "folder")
                  .lineLimit(1).truncationMode(.middle)
              }.help(folder.isEmpty ? "Choose a folder for this project" : folder)
              if !folder.isEmpty {
                Glyph("xmark.circle", "Remove folder selection") { folder = "" }
              }
            }
            Text("You can start with chats and notes, then add a Git checkout to run local agents.")
              .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        } else if case .project = request, let p = source, !p.repo.isEmpty {
          Text(
            "The Garage project \(p.name) and repository \(p.repo) stay linked. This updates the name displayed on this Mac."
          )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(request.button, action: submit).buttonStyle(Primary()).keyboardShortcut(
          .defaultAction
        )
        .disabled(!valid || store.saveError != nil)
      }
    }.padding(24).frame(width: 460).onAppear {
      title = chat?.title ?? source?.displayName ?? ""
      destination = destinations.first?.id
      typing = true
    }
  }
}
