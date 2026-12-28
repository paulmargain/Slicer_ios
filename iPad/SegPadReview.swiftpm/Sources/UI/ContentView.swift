import SwiftUI
import UniformTypeIdentifiers

@main
struct SegPadApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView(state: state)
                .preferredColorScheme(.dark)
        }
    }
}

enum ImportKind {
    case images, segmentation
}

struct ContentView: View {
    @Bindable var state: AppState
    @State private var showImporter = false
    @State private var importKind: ImportKind = .images

    var body: some View {
        ZStack {
            if state.hasVolume {
                EditorView(state: state, openImporter: openImporter)
            } else {
                StartView(state: state, openImporter: openImporter)
            }

            if state.isBusy {
                Color.black.opacity(0.45).ignoresSafeArea()
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text(state.busyMessage).font(.callout).foregroundStyle(.secondary)
                }
                .padding(28)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
            }

            if let toast = state.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 40)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: state.toast)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data],
                      allowsMultipleSelection: importKind == .images) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                if importKind == .segmentation { state.openSegmentation(url: urls[0]) } else { state.open(urls: urls) }
            case .failure(let error):
                state.errorMessage = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $state.showExporter, document: state.exportDocument,
                      contentType: .data, defaultFilename: state.exportFilename) { result in
            state.exportFinished(result)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { state.errorMessage != nil }, set: { if !$0 { state.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(state.errorMessage ?? "")
        }
    }

    private func openImporter(_ kind: ImportKind) {
        importKind = kind
        showImporter = true
    }
}

struct StartView: View {
    @Bindable var state: AppState
    let openImporter: (ImportKind) -> Void
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if state.cases.isEmpty {
                welcome
            } else {
                CaseListView(state: state, openImporter: openImporter)
            }
        }
        .onAppear { state.refreshCases() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { state.refreshCases() } }
    }

    private var welcome: some View {
        VStack(spacing: 28) {
            Spacer()
            VStack(spacing: 8) {
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(.tint)
                Text("SegPad Review").font(.largeTitle.bold())
                Text("Correct NIfTI segmentations with Apple Pencil")
                    .foregroundStyle(.secondary)
            }

            Button {
                openImporter(.images)
            } label: {
                Label("Open Image…", systemImage: "folder")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: 360)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut("o", modifiers: .command)

            Text("Tip: select the image and its segmentation together (.nii or .nii.gz) to open both at once. "
                 + "Or put files in On My iPad › SegPad Review (folders images/ and pred/) to get a case list here. "
                 + "Axial, coronal and sagittal series of the same case open side by side.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if !state.recents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent").font(.headline).padding(.leading, 4)
                    VStack(spacing: 0) {
                        ForEach(state.recents) { item in
                            Button {
                                state.openRecent(item)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "cube.transparent").font(.title3).foregroundStyle(.tint)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).font(.body.weight(.medium)).lineLimit(1)
                                        Text(item.segmentationName.map { "+ \($0)" } ?? "Image only")
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(item.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if item.id != state.recents.last?.id { Divider().padding(.leading, 48) }
                        }
                    }
                    .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
                }
                .frame(maxWidth: 520)
            }
            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.06).ignoresSafeArea())
    }
}

/// Data loading page: every case found in On My iPad › SegPad Review, one tap to open.
struct CaseListView: View {
    @Bindable var state: AppState
    let openImporter: (ImportKind) -> Void
    @State private var filter = ""

    private var shown: [CaseItem] {
        filter.isEmpty ? state.filteredCases
            : state.filteredCases.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    /// Groups in list order, "" for cases without one.
    private func groups(_ cases: [CaseItem]) -> [(key: String, cases: [CaseItem])] {
        var out: [(key: String, cases: [CaseItem])] = []
        for c in cases {
            let k = c.group ?? ""
            if out.last?.key == k { out[out.count - 1].cases.append(c) } else { out.append((k, [c])) }
        }
        return out
    }

    private func title(_ key: String) -> String { CaseItem.groupTitle(key.isEmpty ? nil : key) }

    private func folderButton(_ name: String, key: String?, cases: [CaseItem]) -> some View {
        let on = state.groupFilter == key
        return Button { state.groupFilter = key } label: {
            VStack(spacing: 2) {
                Label(name, systemImage: key == nil ? "square.stack" : "folder").font(.subheadline.weight(.semibold))
                Text("\(cases.filter(\.isDone).count)/\(cases.count) done").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(on ? Color.accentColor.opacity(0.35) : Color(white: 0.15), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let done = state.cases.filter(\.isDone).count
        let unusable = state.cases.filter(\.isUnusable).count
        let slices = state.cases.reduce(0) { $0 + $1.validatedCount }
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cases").font(.largeTitle.bold())
                    Text("\(done) of \(state.cases.count) done · \(slices) slices validated · \(unusable) unusable · On My iPad › SegPad Review")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if let next = state.filteredCases.first(where: { !$0.isDone }) {
                    Button {
                        state.openCase(next)
                    } label: {
                        Label("Next to correct", systemImage: "play.fill").font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                Menu {
                    Button { openImporter(.images) } label: { Label("Open other file…", systemImage: "folder") }
                    Button { state.refreshCases() } label: { Label("Refresh list", systemImage: "arrow.clockwise") }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title2)
                }
            }
            .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 12)

            ProgressView(value: Double(done), total: Double(max(state.cases.count, 1)))
                .padding(.horizontal, 24)

            let folders = groups(state.cases)
            if folders.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        folderButton("All", key: nil, cases: state.cases)
                        ForEach(folders, id: \.key) { g in folderButton(title(g.key), key: g.key, cases: g.cases) }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 2)
                }
                .padding(.top, 14)
            }

            TextField("Search cases", text: $filter)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 24).padding(.vertical, 12)

            List {
                ForEach(groups(shown), id: \.key) { g in
                    Section(folders.count > 1 ? "\(title(g.key)) · \(g.cases.count) cases" : "\(g.cases.count) cases") {
                        ForEach(g.cases) { c in
                            Button {
                                state.openCase(c)
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: c.isUnusable ? "nosign" : c.isDone ? "checkmark.circle.fill" : (c.validatedCount > 0 ? "circle.lefthalf.filled" : "circle"))
                                        .font(.title2)
                                        .foregroundStyle(c.isUnusable ? Color.red : c.isDone ? Color.green : (c.validatedCount > 0 ? Color.orange : Color.secondary))
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text(c.name).font(.body.weight(.medium))
                                            if c.isUnusable { Text("Unusable").font(.caption.weight(.semibold)).foregroundStyle(.red) }
                                        }
                                        HStack(spacing: 8) {
                                            ForEach(c.series) { s in
                                                HStack(spacing: 4) {
                                                    Circle().fill(s.plane?.orientation.tint ?? .gray).frame(width: 7, height: 7)
                                                    Text(s.plane?.rawValue.capitalized ?? s.name)
                                                    if s.validatedCount > 0 {
                                                        Text("\(s.validatedCount)✓").foregroundStyle(.green)
                                                    } else if s.predictionURL == nil && !s.isCorrected {
                                                        Text("no pred").foregroundStyle(.orange)
                                                    }
                                                }
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { state.refreshCases() }
        }
        .background(Color(white: 0.06).ignoresSafeArea())
    }
}
