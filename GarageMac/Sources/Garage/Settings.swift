import SwiftUI

struct SettingsBox<Content: View>: View {
  @ViewBuilder var content: () -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 12, content: content)
      .frame(maxWidth: .infinity, alignment: .leading).padding(16)
      .background(canvas, in: RoundedRectangle(cornerRadius: 13))
      .overlay(RoundedRectangle(cornerRadius: 13).stroke(line))
  }
}

struct Connections: View {
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 7) {
        HStack {
          Mark()
          Text("Settings").font(.title3.weight(.semibold))
        }.padding(.bottom, 17).padding(.leading, 6)
        entry("workspace", "Workspace", "slider.horizontal.3")
        entry("runtime", "Execution", "terminal")
        entry("workflow", "GitHub workflow", "arrow.triangle.branch")
        Divider().padding(.vertical, 7)
        Caption("Connectors").padding(.leading, 10)
        ScrollView {
          VStack(spacing: 4) {
            ForEach(store.catalog.entries) { item in
              entry(item.id, item.name, item.kind.symbol)
            }
            entry("new", "Add connector", "plus")
          }
        }
        Label("Keys stay in Keychain", systemImage: "lock.shield").font(.caption).foregroundStyle(
          .secondary
        ).padding(.leading, 6)
      }.padding(16).frame(width: 204).background(rail)
      line.frame(width: 1)
      VStack(spacing: 0) {
        HStack {
          Text(pageTitle).font(.title2.weight(.semibold)).lineLimit(1)
          Spacer()
          Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(.horizontal, 24).frame(height: 66)
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            if let error = store.catalogError {
              Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            switch store.settingsPage {
            case "workspace": WorkspaceSettings()
            case "runtime": ExecutionSettings()
            case "workflow": GitHubWorkflowSettings().id(store.project.id)
            default:
              ConnectorSettings(initial: store.catalog.entry(store.settingsPage) ?? .custom())
                .id(store.settingsPage)
            }
          }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }.id(store.settingsPage)
      }.background(panel)
    }.frame(width: 792, height: 598).background(canvas).tint(ink)
      .onDisappear { if store.settingsPage == "new" { store.settingsPage = "workspace" } }
  }
  var pageTitle: String {
    if store.settingsPage == "workflow" { return "GitHub workflow" }
    if store.settingsPage == "workspace" { return "Workspace" }
    if store.settingsPage == "runtime" { return "Execution" }
    return store.catalog.entry(store.settingsPage)?.name ?? "Add connector"
  }
  func entry(_ id: String, _ label: String, _ symbol: String) -> some View {
    Button {
      store.settingsPage = id
    } label: {
      HStack(spacing: 10) {
        Image(systemName: symbol).frame(width: 18)
        Text(label).lineLimit(1)
        Spacer(minLength: 0)
      }.padding(.horizontal, 10).frame(height: 35).contentShape(Rectangle())
        .background(
          store.settingsPage == id ? ink.opacity(0.13) : .clear,
          in: RoundedRectangle(cornerRadius: 8)
        )
        .foregroundStyle(store.settingsPage == id || id == "new" ? ink : Color.primary)
    }.buttonStyle(.plain)
  }
}

struct WorkspaceSettings: View {
  @EnvironmentObject var store: Store
  @State var message: String?
  func change(_ update: (inout ConnectorCatalog) -> Void) {
    var catalog = store.catalog
    update(&catalog)
    do {
      try catalog.save(store.disk.directory)
      store.catalog = catalog
      message = nil
    } catch { message = "Could not save workspace preferences." }
  }
  var body: some View {
    if store.available {
      Caption("Current project")
      SettingsBox {
        Label(store.project.displayName, systemImage: "folder.fill").font(.headline)
        if !store.project.repo.isEmpty { Text(store.project.repo).foregroundStyle(.secondary) }
        Text(store.project.path.isEmpty ? "No working folder selected" : store.project.path)
          .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(
            horizontal: false, vertical: true)
        HStack {
          Button("Choose folder…") { store.addFolder(replace: true) }
          if !store.project.path.isEmpty {
            Button("Reveal in Finder") {
              NSWorkspace.shared.selectFile(store.project.path, inFileViewerRootedAtPath: "")
            }
            Spacer()
            Button("Detach") { store.assignFolder(path: "", projectID: store.project.id) }
              .help("Remove this association without changing the folder")
          }
        }
        if let message = store.folderMessage {
          Text(message).foregroundStyle(.orange)
        } else {
          Text(
            store.ready
              ? "Garage starts local runs in a separate worktree from " + store.project.base + "."
              : "Chats and memory work without a folder. To run a local agent, select a Git checkout with a committed branch."
          )
          .foregroundStyle(.secondary)
        }
      }
    }
    Caption("Defaults")
    SettingsBox {
      Picker(
        "New chats",
        selection: Binding(
          get: { store.catalog.preferred }, set: { v in change { $0.preferred = v } })
      ) {
        Text("Codex").tag(Harness.codex)
        Text("Claude Code").tag(Harness.claude)
      }.pickerStyle(.segmented)
      Divider()
      HStack {
        Text("Folder picker starts in")
        Spacer()
        Button("Choose…") {
          if let folder = store.chooseFolder(useDefault: true) {
            change { $0.defaultFolder = folder }
          }
        }
        if !store.catalog.defaultFolder.isEmpty {
          Button("Reset") { change { $0.defaultFolder = "" } }
        }
      }
      Text(
        store.catalog.defaultFolder.isEmpty
          ? "Last location used by macOS" : store.catalog.defaultFolder
      ).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
    }.disabled(store.catalogError != nil)
    if let message { Text(message).foregroundStyle(.orange) }
    Button("Show local workspace files ↗") {
      NSWorkspace.shared.selectFile(store.disk.file.path, inFileViewerRootedAtPath: "")
    }.buttonStyle(.link)
  }
}

struct ExecutionSettings: View {
  @EnvironmentObject var store: Store
  var body: some View {
    Text(
      "Garage runs local agents through their installed CLIs. Sign in through each CLI before starting work."
    ).foregroundStyle(.secondary)
    SettingsBox {
      LabeledContent("Garage runtime", value: store.scan.projects == nil ? "Unavailable" : "Loaded")
      Divider()
      LabeledContent("Codex", value: store.scan.codex == true ? "CLI found" : "Missing")
      LabeledContent("Claude Code", value: store.scan.claude == true ? "CLI found" : "Missing")
      Text(
        "Codex uses App Server for live activity and approvals. Keep Garage open while it works. Executable detection does not verify your account or plan."
      ).font(.callout)
        .foregroundStyle(.secondary)
    }
    if store.available {
      Caption("Codex permissions")
      SettingsBox {
        LabeledContent("Project default") { CodexModePicker(projectDefault: true) }
        Text((store.project.defaultCodexMode ?? .ask).explanation)
        Text("A selection in the composer overrides this default for that chat. Active runs keep their permissions.")
          .font(.callout).foregroundStyle(.secondary)
      }
      #if GARAGE_DEV || UI_CHECK
        OfflineApprovalExample()
      #endif
    }
    #if GARAGE_DEV || UI_CHECK
    IssuePolicySettings()
    #else
    if store.config?.triage == true { IssuePolicySettings().id(store.project.id) }
    #endif
    Caption("Project dispatch")
    SettingsBox {
      if let c = store.config {
        LabeledContent("Repository", value: c.repo)
        LabeledContent("Configured agent", value: c.agent)
        LabeledContent("Dispatch setting", value: c.dispatch ? "Enabled" : "Off")
        LabeledContent("Triage approval", value: c.triage ? "Required" : "Off · filing disabled")
        Text(
          "These values come from the local Garage configuration. The background service uses the keys it loaded at startup."
        ).foregroundStyle(.secondary)
      } else {
        Text("Local project").font(.headline)
        Text(
          "For Devin dispatch, select a project registered in Garage’s projects.toml with GitHub, Devin and triage configured."
        ).foregroundStyle(.secondary)
      }
    }
    Button("Refresh local configuration") { store.refresh(discover: true) }.disabled(store.syncing)
  }
}

struct ConnectorSettings: View {
  @EnvironmentObject var store: Store
  @State var item: Connector
  @State var token = ""
  @State var ref = ""
  @State var notice: String?
  @State var failure: String?
  @State var read: Note?
  @State var loading = false
  @State var remove = false
  @State var verified = false
  init(initial: Connector) { _item = State(initialValue: initial) }
  var saved: Connector? { store.catalog.entry(item.id) }
  var dirty: Bool { item != saved || !token.isEmpty }
  var builtIn: Bool { item.kind != .custom }
  var fallback: Bool {
    switch item.kind {
    case .github: return store.scan.githubConfigured == true
    case .devin: return store.scan.devinConfigured == true
    case .custom: return false
    }
  }
  var status: String {
    if saved?.hasKey == true { return "Key saved in Keychain" }
    if fallback { return "Using Garage configuration" }
    if !builtIn && saved != nil { return "Saved without authentication" }
    return "Not configured"
  }
  var explanation: String {
    switch item.kind {
    case .github:
      return
        "Read issues and pull requests. The saved token also handles GitHub filing and approval actions you confirm in Garage."
    case .devin:
      return
        "Read an existing Devin session and import its result. New work still goes through the project's GitHub approval flow."
    case .custom:
      return
        "Read JSON, Markdown or plain text from an HTTPS endpoint. Garage sends a GET only when you click Fetch. No chat or project data is attached."
    }
  }
  var body: some View {
    Text(explanation).foregroundStyle(.secondary).lineSpacing(2)
    SettingsBox {
      HStack {
        Image(systemName: item.kind.symbol).foregroundStyle(ink)
        Text(status).fontWeight(.medium)
        Spacer()
        if item.hasKey || fallback || verified {
          Text(verified && !dirty ? "Read verified" : "Unverified").foregroundStyle(.secondary)
            .font(.caption)
        }
      }
      Divider()
      if !builtIn {
        TextField("Connector name", text: $item.name)
        TextField("https://example.org/context", text: $item.endpoint)
        Text("Keep credentials out of the URL. Redirects are blocked.").font(.caption)
          .foregroundStyle(.secondary)
      }
      if item.kind == .devin { TextField("Organization ID", text: $item.organization) }
      SecureField(
        item.hasKey
          ? "Leave blank to keep existing key"
          : item.kind == .github
            ? "Personal access token" : builtIn ? "Devin API key" : "Bearer token (optional)",
        text: $token
      )
      .autocorrectionDisabled()
      if builtIn {
        #if GARAGE_DEV || UI_CHECK
        Text("Development build · Background dispatch disabled").font(.caption)
        #else
        Toggle("Use this key for background dispatch", isOn: $item.shareWithService)
        #endif
        if item.shareWithService || saved?.shareWithService == true {
          Text(
            "Applies to every project after the updated Garage service restarts. macOS may ask for Keychain access. Removing a key restores the service’s configured fallback on restart."
          ).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      HStack {
        if item.hasKey || (!builtIn && saved != nil) {
          Button(builtIn ? "Remove key…" : "Remove connector…", role: .destructive) {
            remove = true
          }
        }
        Spacer()
        Button(builtIn ? "Save key" : "Save connector") { save() }.buttonStyle(Primary())
          .disabled(!dirty || store.catalogError != nil)
      }
    }.textFieldStyle(.roundedBorder).controlSize(.large).disabled(loading)
    if let failure {
      Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(
        horizontal: false, vertical: true)
    }
    if let notice { Label(notice, systemImage: "checkmark.circle").foregroundStyle(ink) }
    if let current = saved {
      Caption("Read-only import")
      SettingsBox {
        if builtIn {
          TextField(
            item.kind == .github ? "owner/repository#123 or issue / PR URL" : "Session ID or URL",
            text: $ref
          )
          .textFieldStyle(.roundedBorder).controlSize(.large)
        } else {
          Text(current.endpoint).font(.callout.monospaced()).textSelection(.enabled)
        }
        HStack {
          if loading { ProgressView().controlSize(.small) }
          Text("Preview before saving to memory.").foregroundStyle(.secondary).font(.callout)
          Spacer()
          Button("Fetch & preview") { fetch(current) }.disabled(
            loading || dirty || (builtIn && (ref.isEmpty || (!item.hasKey && !fallback))))
        }
      }
    }
    Color.clear.frame(height: 1)
      .confirmationDialog("Remove this connection?", isPresented: $remove) {
        Button(builtIn ? "Remove app key" : "Remove connector", role: .destructive) {
          save(removing: true)
        }
      } message: {
        Text(
          "Saved project notes stay on this Mac. Existing Garage environment credentials are unchanged."
        )
      }
      .sheet(item: $read) { note in
        ImportPreview(note: note) { saved in
          notice = saved
          read = nil
        }.environmentObject(store)
      }
  }
  func save(removing: Bool = false) {
    var next = store.catalog
    verified = false
    failure = nil
    notice = nil
    do {
      try next.update(
        removing ? (saved ?? item) : item, secret: token, remove: removing,
        directory: store.disk.directory, vault: store.vault)
      store.catalog = next
      token = ""
      if let fresh = next.entry(item.id) {
        item = fresh
        store.settingsPage = item.id
        notice = removing ? "App key removed." : "Saved locally. Fetch a resource to verify access."
      } else {
        store.settingsPage = "workspace"
      }
    } catch { failure = error.localizedDescription }
  }
  func fetch(_ current: Connector) {
    verified = false
    failure = nil
    notice = nil
    loading = true
    var q = Query("readConnector")
    q.connector = current
    q.resource = ref
    do { if current.hasKey { q.credential = try store.vault.get(current.account) } } catch {
      failure = error.localizedDescription
      loading = false
      return
    }
    Task {
      let result = await Bridge.call(q)
      loading = false
      if let title = result.title, let body = result.content {
        read = Note(title: title, body: body)
        notice = "Read succeeded."
        verified = true
      } else {
        failure = result.error ?? "Read failed."
      }
    }
  }
}

struct ImportPreview: View {
  @EnvironmentObject var store: Store
  @Environment(\.dismiss) var dismiss
  @State var note: Note
  let completion: (String) -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Review imported context").font(.title2.bold())
      Text(
        "Check for sensitive data and instructions you don’t trust. Imported notes stay unpinned until you choose to share them."
      ).foregroundStyle(.secondary)
      TextField("Note title", text: $note.title).textFieldStyle(.roundedBorder)
      TextEditor(text: $note.body).font(.body.monospaced()).padding(10).scrollContentBackground(
        .hidden
      ).background(canvas, in: RoundedRectangle(cornerRadius: 10))
      if let error = store.saveError { Text(error).foregroundStyle(.orange) }
      if store.available { Label(store.project.displayName, systemImage: "folder").lineLimit(1) }
      HStack {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Group {
          Button("Save to memory") { add(false) }
          Button("Save & attach to draft") { add(true) }.buttonStyle(Primary())
        }.disabled(
          !store.available || store.saveError != nil || note.title.isEmpty || note.body.isEmpty)
      }
    }.padding(22).frame(width: 560, height: 475)
  }
  func add(_ attach: Bool) {
    var project = store.project
    project.notes.append(note)
    if attach { project.thread.draft.notes.insert(note.id) }
    store.project = project
    guard store.saveError == nil else { return }
    completion(attach ? "Saved and attached to this draft." : "Saved to project memory.")
  }
}

struct GitHubWorkflowSettings: View {
  @EnvironmentObject var store: Store
  @State private var settings: WorkflowSettings?
  @State private var health = [UUID: String]()
  @State private var issue: String?
  @State private var saving = false

  private func load(_ scope: String? = nil, _ mode: String? = nil) async {
    guard !saving else { return }
    saving = true
    defer { saving = false }
    #if GARAGE_DEV || UI_CHECK
    var sample = settings ?? WorkflowSettings(owner: "sample", mode: "draft", repo: "sample/demo", override: "inherit")
    if scope == "global" { sample.mode = mode ?? "local" }
    if scope == "repo" { sample.override = mode ?? "inherit" }
    settings = sample
    for project in store.library.projects { health[project.id] = "Offline sample · No GitHub requests" }
    #else
    var query = Query("workflowSettings", store.project)
    query.scope = scope
    query.workflowMode = mode
    query.workflowRepo = settings?.repo
    let result = await Bridge.call(query)
    issue = result.error
    if let value = result.workflowSettings { settings = value }
    for project in store.library.projects where !project.path.isEmpty {
      if Task.isCancelled { break }
      let row = await Bridge.call(Query("workflowHealth", project))
      health[project.id] = row.summary ?? row.error
    }
    #endif
  }

  func selector(_ label: String, _ scope: String, _ mode: String) -> some View {
    Picker(label, selection: Binding(get: { mode }, set: { value in Task { await load(scope, value) } })) {
      if scope == "repo" { Text("Use global default").tag("inherit") }
      Text("Automatic draft PR").tag("draft")
      Text("Keep local").tag("local")
    }.disabled(saving)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      #if GARAGE_DEV || UI_CHECK
      Text("Offline preview · Example settings only").foregroundStyle(.secondary)
      #endif
      if let settings {
        Caption("Shared with Codex")
        SettingsBox {
          selector("All repositories owned by " + (settings.owner.isEmpty ? "your GitHub account" : settings.owner), "global", settings.mode)
          Text("Fetch the default branch, isolate changes, test, commit and open a draft pull request. Public repositories expose the changes.").font(.callout)
          if settings.repo.isEmpty {
            Text("No GitHub origin for this project. Changes stay local.").foregroundStyle(.secondary)
          } else {
            selector(settings.repo, "repo", settings.override)
          }
          Label("Merge and deployment each require your approval.", systemImage: "lock.shield")
          Text("Applies to new local Codex and Claude Code tasks. External dispatch uses its own service settings.").font(.caption)
        }
        HStack {
          Caption("Repository health")
          Spacer()
          Button("Refresh") { Task { await load() } }.disabled(saving)
        }
        SettingsBox {
          ForEach(store.library.projects) { project in
            VStack(alignment: .leading, spacing: 3) {
              Text(project.displayName).fontWeight(.medium)
              Text(health[project.id] ?? (project.path.isEmpty ? "No folder" : "—")).font(.caption)
                .foregroundStyle(.secondary).textSelection(.enabled)
            }
          }
          Text("Ahead and behind counts use the last fetched refs.").font(.caption).foregroundStyle(.secondary)
        }
      }
      if saving { ProgressView() }
      if let issue { Text(issue).foregroundStyle(.orange) }
    }.task { await load() }
  }
}
