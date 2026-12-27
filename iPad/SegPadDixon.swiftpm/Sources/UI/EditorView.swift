import SwiftUI

struct EditorView: View {
    @Bindable var state: AppState
    let openImporter: (ImportKind) -> Void
    @State private var confirmClose = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(spacing: 0) {
                ViewerArea(state: state)
                if state.showPanel {
                    Divider()
                    SidePanel(state: state)
                        .frame(width: 250)
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .background(keyboardShortcuts)
        .confirmationDialog("Close without saving?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Save and close") { if state.saveAll(force: false) { state.closeVolume() } }
            Button("Close without saving", role: .destructive) { state.closeVolume() }
        } message: {
            Text("The segmentation has unsaved changes.")
        }
    }

    private var isCase: Bool { state.currentCase != nil }

    private var topBar: some View {
        HStack(spacing: 14) {
            if isCase {
                Button {
                    state.backToCases()
                } label: {
                    Label("Cases", systemImage: "chevron.left").font(.body.weight(.semibold))
                }
            } else {
                Menu {
                    Button { openImporter(.images) } label: { Label("Open Image…", systemImage: "photo.stack") }
                    Button { openImporter(.segmentation) } label: { Label("Open Segmentation…", systemImage: "square.stack.3d.up") }
                    Divider()
                    Button { state.save() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                    Button { state.saveAs() } label: { Label("Save As…", systemImage: "square.and.arrow.down.on.square") }
                    Divider()
                    Button(role: .destructive) {
                        if state.isDirty { confirmClose = true } else { state.closeVolume() }
                    } label: { Label("Close", systemImage: "xmark") }
                } label: {
                    Image(systemName: "folder")
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(state.currentCase?.name ?? state.panes.first?.volume.name ?? "").font(.headline).lineLimit(1)
                    if state.isDirty { Circle().fill(.orange).frame(width: 7, height: 7) }
                }
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }

            Spacer(minLength: 8)

            if state.panes.count > 1 {
                Menu {
                    Picker("Layout", selection: Binding(get: { state.layout }, set: { l in
                        withAnimation(.snappy(duration: 0.25)) { state.layout = l; state.maximized = nil }
                    })) {
                        ForEach(ViewLayout.allCases) { l in Label(l.title, systemImage: l.systemImage).tag(l) }
                    }
                    Picker("Main view", selection: Binding(get: { state.primary }, set: { i in
                        withAnimation(.snappy(duration: 0.25)) { state.primary = i; state.maximized = nil }
                    })) {
                        ForEach(state.panes) { p in Text(p.title).tag(p.id) }
                    }
                    Divider()
                    Button { state.resetViews() } label: { Label("Reset zoom", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
                } label: {
                    Image(systemName: state.layout.systemImage)
                }
            }

            Button { state.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!state.canUndo)
            Button { state.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!state.canRedo)

            Menu {
                Toggle("Linked cursor", isOn: Binding(get: { state.showCrosshair }, set: { state.showCrosshair = $0; state.invalidate() }))
                Toggle("Slice lines of the other views", isOn: Binding(get: { state.showReferenceLines }, set: { state.showReferenceLines = $0; state.invalidate() }))
                Toggle("Smooth image", isOn: Binding(get: { state.smoothImage }, set: { state.smoothImage = $0; state.invalidate() }))
                Toggle("Segment outlines", isOn: Binding(get: { state.showOutline }, set: { state.showOutline = $0; state.invalidate() }))
                Divider()
                Button { state.resetViews() } label: { Label("Reset zoom", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
            } label: {
                Image(systemName: "gearshape")
            }

            Button {
                withAnimation(.snappy(duration: 0.25)) { state.showPanel.toggle() }
            } label: {
                Image(systemName: "sidebar.right")
            }

            if isCase {
                if state.previousCase != nil {
                    Button { state.openPrevious() } label: { Image(systemName: "backward.fill") }
                }
                Button {
                    state.finishAndNext()
                } label: {
                    Label("Next case", systemImage: "forward.fill").font(.body.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    state.save()
                } label: {
                    Label("Save", systemImage: "checkmark").font(.body.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .font(.title3)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(white: 0.09))
    }

    private var subtitle: String {
        if isCase {
            let p = state.panes.first { $0.isEditable }
            return "Dixon sagittal · \(p?.validated.count ?? 0) of \(p?.depth ?? 0) slices validated"
        }
        guard let v = state.panes.first?.volume else { return "" }
        let s = v.spacing
        return "\(v.dims.x)×\(v.dims.y)×\(v.dims.z) · " + String(format: "%.2g×%.2g×%.2g mm", s.x, s.y, s.z)
    }

    /// Hardware keyboard shortcuts (Magic Keyboard). They act on the large view.
    private var keyboardShortcuts: some View {
        Group {
            Button("") { state.scroll(state.maximized ?? state.primary, by: 1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { state.scroll(state.maximized ?? state.primary, by: -1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { state.toggleValidated(state.maximized ?? state.primary) }.keyboardShortcut(.return, modifiers: .command)
            Button("") { state.undo() }.keyboardShortcut("z", modifiers: .command)
            Button("") { state.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            Button("") { state.save() }.keyboardShortcut("s", modifiers: .command)
            Button("") { state.select(tool: .paint) }.keyboardShortcut("1", modifiers: .command)
            Button("") { state.select(tool: .draw) }.keyboardShortcut("2", modifiers: .command)
            Button("") { state.select(tool: .erase) }.keyboardShortcut("3", modifiers: .command)
            Button("") { state.select(tool: .fill) }.keyboardShortcut("4", modifiers: .command)
            Button("") { state.toggleBlend() }.keyboardShortcut("b", modifiers: [])
            Button("") { state.toggleLock(state.maximized ?? state.primary) }.keyboardShortcut("l", modifiers: [])
            Button("") { state.showNextVersion(state.primary) }.keyboardShortcut("v", modifiers: [])
            Button("") { state.selectSegment(offset: 1) }.keyboardShortcut(.tab, modifiers: [])
        }
        .opacity(0)
        .allowsHitTesting(false)
    }
}

// MARK: - Series views and layouts

struct ViewerArea: View {
    @Bindable var state: AppState

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width >= geo.size.height
            let ids = state.panes.map(\.id)
            let primary = ids.contains(state.primary) ? state.primary : (ids.first ?? 0)
            Group {
                if let m = state.maximized, ids.contains(m) {
                    SlicePane(state: state, index: m)
                } else if ids.count <= 1 || state.layout == .single {
                    SlicePane(state: state, index: primary)
                } else if state.layout == .threeColumns {
                    if landscape {
                        HStack(spacing: 2) { ForEach(ids, id: \.self) { SlicePane(state: state, index: $0) } }
                    } else {
                        VStack(spacing: 2) { ForEach(ids, id: \.self) { SlicePane(state: state, index: $0) } }
                    }
                } else {
                    let others = ids.filter { $0 != primary }
                    if landscape {
                        HStack(spacing: 2) {
                            SlicePane(state: state, index: primary).frame(width: geo.size.width * 0.62)
                            VStack(spacing: 2) { ForEach(others, id: \.self) { SlicePane(state: state, index: $0) } }
                        }
                    } else {
                        VStack(spacing: 2) {
                            SlicePane(state: state, index: primary).frame(height: geo.size.height * 0.62)
                            HStack(spacing: 2) { ForEach(others, id: \.self) { SlicePane(state: state, index: $0) } }
                        }
                    }
                }
            }
        }
        .background(Color(white: 0.15))
    }
}

struct SlicePane: View {
    @Bindable var state: AppState
    let index: Int

    var body: some View {
        if let pane = state.pane(index) {
            content(pane)
        } else {
            Color.black
        }
    }

    private func content(_ pane: SeriesPane) -> some View {
        ZStack {
            SliceViewRepresentable(state: state, paneIndex: index)
                .id("\(state.currentCase?.name ?? pane.volume.name)-\(index)")

            // Edge letters
            let e = pane.orientation.edgeLabels
            ZStack {
                Text(e.left).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6)
                Text(e.right).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 6)
                Text(e.top).frame(maxHeight: .infinity, alignment: .top).padding(.top, 52)
                Text(e.bottom).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, state.blendPartner(of: index) == nil ? 34 : 78)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.55))
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                header(pane)
                if let v = pane.shownVersion {
                    Text("v\(v) prediction · view only, your corrections are on \(pane.currentVersion)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.purple.opacity(0.85), in: Capsule())
                        .foregroundStyle(.white)
                        .allowsHitTesting(false)
                }
                Spacer()
                if let other = state.blendPartner(of: index) {
                    BlendBar(state: state, first: "Dixon", second: other.title)
                        .padding(.bottom, 4)
                }
                SliceScrubber(state: state, pane: pane)
                    .frame(height: 30)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
            }

            if state.adjustingWindowPane == index {
                Text("W \(Int(pane.windowWidth))   L \(Int(pane.windowLevel))")
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .overlay(
            Rectangle().stroke(pane.isValidated ? Color.green.opacity(0.8) : .clear, lineWidth: 3)
                .allowsHitTesting(false)
        )
        .clipped()
    }

    private func header(_ pane: SeriesPane) -> some View {
        let (n, total) = pane.displaySlice
        return HStack(spacing: 6) {
            Menu {
                if state.panes.count > 1 {
                    Button { state.makePrimary(index) } label: { Label("Make large view", systemImage: "rectangle.inset.filled") }
                    Button { state.toggleMaximize(index) } label: { Label(state.maximized == index ? "Restore" : "Full screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                    Divider()
                }
                Button("Auto contrast") { state.autoWindow(index) }
                Button("Full range contrast") { state.fullRangeWindow(index) }
                if !pane.validated.isEmpty {
                    Divider()
                    Button { state.jumpToValidated(index, forward: false) } label: { Label("Previous validated slice", systemImage: "chevron.up") }
                    Button { state.jumpToValidated(index, forward: true) } label: { Label("Next validated slice", systemImage: "chevron.down") }
                }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(pane.tint).frame(width: 9, height: 9)
                    Text(pane.title).font(.caption.weight(.semibold))
                    Text("\(n)/\(total)").font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .foregroundStyle(.white)
            if !pane.earlierMaps.isEmpty {
                Picker("Prediction", selection: Binding(get: { pane.shownVersion }, set: { state.show(index, version: $0) })) {
                    ForEach(pane.earlierMaps.keys.sorted(), id: \.self) { v in Text("v\(v)").tag(Int?.some(v)) }
                    Text(pane.currentVersion).tag(Int?.none)
                }
                .pickerStyle(.segmented)
                .frame(width: CGFloat(52 * (pane.earlierMaps.count + 1)))
                .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            }
            Spacer(minLength: 4)
            if pane.item != nil && !pane.isEditable {
                Text("Reference").font(.caption).foregroundStyle(.white.opacity(0.55)).padding(.trailing, 6)
            } else if pane.item != nil {
                Button {
                    state.toggleLock(index)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: pane.isLocked ? "lock.fill" : "lock.open")
                        Text(pane.isLocked ? "Locked" : "Lock")
                    }
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(pane.isLocked ? Color.orange.opacity(0.9) : Color.black.opacity(0.55), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(pane.isLocked ? 0 : 0.4), lineWidth: 1))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(pane.isLocked ? "Unlock slice" : "Lock slice")
                Button {
                    state.toggleValidated(index)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: pane.isValidated ? "checkmark.seal.fill" : "checkmark.seal")
                        Text(pane.isValidated ? "Validated" : "Validate")
                        if !pane.validated.isEmpty {
                            Text("\(pane.validated.count)").font(.caption.monospacedDigit())
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.white.opacity(0.2), in: Capsule())
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(pane.isValidated ? Color.green.opacity(0.85) : Color.black.opacity(0.55), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(pane.isValidated ? 0 : 0.4), lineWidth: 1))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
    }
}

/// Fades the Dixon into the other sagittal series. Tapping a name switches to it at once.
struct BlendBar: View {
    @Bindable var state: AppState
    let first: String
    let second: String

    var body: some View {
        HStack(spacing: 10) {
            name(first, active: state.blend < 0.5) { state.blend = 0 }
            Slider(value: $state.blend, in: 0...1)
                .accessibilityLabel("Fade between \(first) and \(second)")
            name(second, active: state.blend >= 0.5) { state.blend = 1 }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .background(.black.opacity(0.55), in: Capsule())
        .frame(maxWidth: 420)
        .padding(.horizontal, 10)
    }

    private func name(_ t: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(active ? 1 : 0.55))
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A bar along the bottom of each view: drag anywhere on it to jump through the stack.
/// Green ticks mark validated slices, orange ticks edited ones.
struct SliceScrubber: View {
    let state: AppState
    let pane: SeriesPane

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width - 16, 1)
            let f = pane.displayFraction(pane.slice)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.16)).frame(height: 4)
                ForEach(Array(pane.edited.subtracting(pane.validated)), id: \.self) { s in
                    Rectangle().fill(.orange.opacity(0.9)).frame(width: 2, height: 10)
                        .offset(x: 7 + pane.displayFraction(s) * w)
                }
                ForEach(Array(pane.validated), id: \.self) { s in
                    Rectangle().fill(.green).frame(width: 3, height: 14)
                        .offset(x: 6.5 + pane.displayFraction(s) * w)
                }
                Capsule().fill(pane.tint.opacity(0.9))
                    .frame(width: 16, height: 10)
                    .offset(x: f * w)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                state.jump(pane.id, toFraction: Double((g.location.x - 8) / w))
            })
        }
    }
}
