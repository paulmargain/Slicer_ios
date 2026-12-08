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
                        .frame(width: 310)
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .background(keyboardShortcuts)
        .confirmationDialog("Close without saving?", isPresented: $confirmClose, titleVisibility: .visible) {
            Button("Save and close") { if state.save() { state.closeVolume() } }
            Button("Close without saving", role: .destructive) { state.closeVolume() }
        } message: {
            Text("The segmentation has unsaved changes.")
        }
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            if state.currentCase != nil {
                Button {
                    if state.isDirty { confirmClose = true } else { state.backToCases() }
                } label: {
                    Label("Cases", systemImage: "chevron.left").font(.body.weight(.semibold))
                }
            }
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

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(state.volume?.name ?? "").font(.headline).lineLimit(1)
                    if state.isDirty { Circle().fill(.orange).frame(width: 7, height: 7) }
                }
                if let v = state.volume {
                    Text("\(v.dims.x)×\(v.dims.y)×\(v.dims.z) · \(spacingText(v))")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Menu {
                Picker("Layout", selection: Binding(get: { state.layout }, set: { l in
                    withAnimation(.snappy(duration: 0.25)) { state.layout = l; state.maximized = nil }
                })) {
                    ForEach(ViewLayout.allCases) { l in Label(l.title, systemImage: l.systemImage).tag(l) }
                }
                Picker("Main view", selection: Binding(get: { state.primary }, set: { o in
                    withAnimation(.snappy(duration: 0.25)) { state.primary = o; state.maximized = nil }
                })) {
                    ForEach(SliceOrientation.allCases) { o in Text(o.title).tag(o) }
                }
                Divider()
                Button { state.resetViews() } label: { Label("Reset zoom", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
            } label: {
                Image(systemName: state.layout.systemImage)
            }

            Menu {
                Button("Auto") { state.autoWindow() }
                Button("Full range") { state.fullRangeWindow() }
                if state.volume?.isProbablyCT == true {
                    Divider()
                    ForEach(WindowPreset.ct) { p in
                        Button("\(p.name)  (W \(Int(p.window)) / L \(Int(p.level)))") { state.applyPreset(p) }
                    }
                }
            } label: {
                Image(systemName: "circle.lefthalf.filled")
            }

            Button { state.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!state.canUndo)
            Button { state.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!state.canRedo)

            Toggle(isOn: Binding(get: { state.showCrosshair }, set: { state.showCrosshair = $0; state.invalidate() })) {
                Image(systemName: "plus.viewfinder")
            }
            .toggleStyle(.button)

            Menu {
                Toggle("Finger draws (no Pencil)", isOn: $state.fingerDraws)
                Toggle("Smooth image", isOn: Binding(get: { state.smoothImage }, set: { state.smoothImage = $0; state.invalidate() }))
                Toggle("Segment outlines", isOn: Binding(get: { state.showOutline }, set: { state.showOutline = $0; state.invalidate() }))
            } label: {
                Image(systemName: "gearshape")
            }

            Button {
                withAnimation(.snappy(duration: 0.25)) { state.showPanel.toggle() }
            } label: {
                Image(systemName: "sidebar.right")
            }

            if state.currentCase != nil {
                Button {
                    state.save()
                } label: {
                    Label("Save", systemImage: "checkmark").font(.body.weight(.semibold))
                }
                .buttonStyle(.bordered)
                Button {
                    state.saveAndNext()
                } label: {
                    Label("Save & Next", systemImage: "forward.fill").font(.body.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    state.save()
                } label: {
                    Label("Save", systemImage: "checkmark")
                        .font(.body.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .font(.title3)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(white: 0.09))
    }

    private func spacingText(_ v: ImageVolume) -> String {
        let s = v.spacing
        return String(format: "%.2g×%.2g×%.2g mm", s.x, s.y, s.z)
    }

    /// Hardware keyboard shortcuts (Magic Keyboard).
    private var keyboardShortcuts: some View {
        Group {
            Button("") { state.scroll(state.maximized ?? state.primary, by: 1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { state.scroll(state.maximized ?? state.primary, by: -1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { state.undo() }.keyboardShortcut("z", modifiers: .command)
            Button("") { state.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            Button("") { state.save() }.keyboardShortcut("s", modifiers: .command)
            Button("") { state.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
            Button("") { openImporter(.images) }.keyboardShortcut("o", modifiers: .command)
            Button("") { state.select(tool: .paint) }.keyboardShortcut("1", modifiers: .command)
            Button("") { state.select(tool: .draw) }.keyboardShortcut("2", modifiers: .command)
            Button("") { state.select(tool: .erase) }.keyboardShortcut("3", modifiers: .command)
            Button("") { state.select(tool: .fill) }.keyboardShortcut("4", modifiers: .command)
            Button("") { state.select(tool: .threshold) }.keyboardShortcut("5", modifiers: .command)
            Button("") { state.selectSegment(offset: 1) }.keyboardShortcut(.tab, modifiers: [])
        }
        .opacity(0)
        .allowsHitTesting(false)
    }
}

// MARK: - Slice views and layouts

struct ViewerArea: View {
    @Bindable var state: AppState

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width >= geo.size.height
            Group {
                if let m = state.maximized {
                    SlicePane(state: state, orientation: m)
                } else {
                    switch state.layout {
                    case .single:
                        SlicePane(state: state, orientation: state.primary)
                    case .threeColumns:
                        if landscape {
                            HStack(spacing: 2) { allPanes }
                        } else {
                            VStack(spacing: 2) { allPanes }
                        }
                    case .onePlusTwo:
                        if landscape {
                            HStack(spacing: 2) {
                                SlicePane(state: state, orientation: state.primary)
                                    .frame(width: geo.size.width * 0.64)
                                VStack(spacing: 2) { secondaryPanes }
                            }
                        } else {
                            VStack(spacing: 2) {
                                SlicePane(state: state, orientation: state.primary)
                                    .frame(height: geo.size.height * 0.64)
                                HStack(spacing: 2) { secondaryPanes }
                            }
                        }
                    }
                }
            }
        }
        .background(Color(white: 0.15))
    }

    @ViewBuilder private var allPanes: some View {
        ForEach(SliceOrientation.allCases) { o in SlicePane(state: state, orientation: o) }
    }

    @ViewBuilder private var secondaryPanes: some View {
        ForEach(SliceOrientation.allCases.filter { $0 != state.primary }) { o in
            SlicePane(state: state, orientation: o)
        }
    }
}

struct SlicePane: View {
    @Bindable var state: AppState
    let orientation: SliceOrientation

    var body: some View {
        ZStack {
            SliceViewRepresentable(state: state, orientation: orientation)
                .id(orientation)

            // Edge letters
            let e = orientation.edgeLabels
            ZStack {
                Text(e.left).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6)
                Text(e.right).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 6)
                Text(e.top).frame(maxHeight: .infinity, alignment: .top).padding(.top, 30)
                Text(e.bottom).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 30)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.55))
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                header
                Spacer()
                SliceScrubber(state: state, orientation: orientation)
                    .frame(height: 26)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
            }

            // In finger mode one finger draws, so give big buttons to step through slices.
            if state.fingerDraws {
                VStack(spacing: 14) {
                    Spacer()
                    SliceStepButton(systemImage: "chevron.up") { state.scroll(orientation, by: 1) }
                    SliceStepButton(systemImage: "chevron.down") { state.scroll(orientation, by: -1) }
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 10)
            }

            if state.isAdjustingWindow {
                Text("W \(Int(state.windowWidth))   L \(Int(state.windowLevel))")
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .clipped()
    }

    private var header: some View {
        let (n, total) = state.displaySlice(for: orientation)
        return HStack(spacing: 8) {
            Button {
                withAnimation(.snappy(duration: 0.25)) {
                    if state.maximized != nil {
                        state.maximized = nil
                    } else {
                        state.primary = orientation
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(orientation.tint).frame(width: 9, height: 9)
                    Text(orientation.title).font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.black.opacity(0.45), in: Capsule())
            }
            .buttonStyle(.plain)
            Spacer()
            Text("\(n) / \(total)")
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.45), in: Capsule())
                .allowsHitTesting(false)
        }
        .foregroundStyle(.white)
        .padding(6)
    }
}

/// A thin bar along the bottom of each view: drag anywhere on it to jump through the stack.
struct SliceScrubber: View {
    let state: AppState
    let orientation: SliceOrientation

    var body: some View {
        GeometryReader { geo in
            let position = state.displaySlice(for: orientation)
            let f = position.1 > 1 ? CGFloat(position.0 - 1) / CGFloat(position.1 - 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.16)).frame(height: 4)
                Capsule().fill(orientation.tint.opacity(0.9))
                    .frame(width: 16, height: 10)
                    .offset(x: f * (geo.size.width - 16))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                state.jump(orientation, toFraction: Double((g.location.x - 8) / max(geo.size.width - 16, 1)))
            })
        }
    }
}

/// A large previous/next slice button. Tap for one slice; hold to keep moving.
struct SliceStepButton: View {
    let systemImage: String
    let action: () -> Void
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 30, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 72, height: 72)
            .background(.black.opacity(0.5), in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1.5))
            .contentShape(Circle())
            .onLongPressGesture(minimumDuration: 0, maximumDistance: 60, perform: {}, onPressingChanged: { pressing in
                repeatTask?.cancel()
                guard pressing else { return }
                action()
                repeatTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    while !Task.isCancelled {
                        action()
                        try? await Task.sleep(for: .milliseconds(70))
                    }
                }
            })
            .accessibilityAddTraits(.isButton)
    }
}
