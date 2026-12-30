import SwiftUI

/// Segments and tools, in the order they are used: pick a segment, pick a tool, tune it.
struct SidePanel: View {
    @Bindable var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                segmentsSection
                toolsSection
                optionsSection
                displaySection
                helpSection
            }
            .padding(12)
        }
        .background(Color(white: 0.08))
    }

    // MARK: Segments

    private var segmentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("Segments")
                Spacer()
                let anyVisible = state.segments.contains { $0.visible }
                Button { state.setAllVisible(!anyVisible) } label: {
                    Label(anyVisible ? "Hide all" : "Show all", systemImage: anyVisible ? "eye.slash" : "eye")
                        .font(.subheadline.weight(.semibold))
                }
            }
            VStack(spacing: 4) {
                ForEach($state.segments) { $segment in
                    SegmentRow(state: state, segment: $segment, selected: segment.id == state.selectedSegmentID)
                }
            }
        }
    }

    // MARK: Tools

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Pencil tool")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                ForEach(Tool.allCases) { t in
                    Button {
                        state.select(tool: t)
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: t.systemImage).font(.title2)
                            Text(t.title).font(.caption.weight(.medium))
                        }
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(state.tool == t ? Color.accentColor.opacity(0.35) : Color(white: 0.15),
                                    in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .stroke(state.tool == t ? Color.accentColor : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(state.tool.hint).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Tool options

    @ViewBuilder private var optionsSection: some View {
        switch state.tool {
        case .paint, .erase:
            brushOptions
        case .draw:
            Toggle("Overwrite other segments", isOn: $state.overwriteOthers).font(.subheadline)
        case .fill:
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Fill")
                LabeledSlider(title: "Tolerance", value: $state.fillTolerance, range: 0.01...0.5,
                              text: "\(Int(state.fillTolerance * 100))% of window")
                Toggle("Overwrite other segments", isOn: $state.overwriteOthers).font(.subheadline)
            }
        }
    }

    private var brushOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Brush")
            LabeledSlider(title: "Size",
                          value: Binding(get: { log(state.brushRadiusMM / 0.25) / log(80) },
                                         set: { state.brushRadiusMM = 0.25 * pow(80, $0) }),
                          range: 0...1,
                          text: String(format: "%.1f mm", state.brushRadiusMM))
            HStack(spacing: 6) {
                ForEach([0.5, 1.0, 2.0, 4.0, 8.0], id: \.self) { r in
                    Button(r < 1 ? String(format: "%.1f", r) : String(format: "%.0f", r)) { state.brushRadiusMM = r }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            Toggle("Pressure sets size", isOn: $state.pressureSizing).font(.subheadline)
            if state.tool == .paint {
                Toggle("Overwrite other segments", isOn: $state.overwriteOthers).font(.subheadline)
            }
        }
    }

    // MARK: Display / help

    private var displaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Display")
            LabeledSlider(title: "Fill opacity",
                          value: Binding(get: { Double(state.fillOpacity) },
                                         set: { state.fillOpacity = Float($0); state.invalidate() }),
                          range: 0...1, text: "\(Int(state.fillOpacity * 100))%")
        }
    }

    private var helpSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("Gestures")
            Group {
                Text("Pencil: edit · double tap Pencil: eraser")
                Text("1 finger drag: slices · hold + drag: contrast")
                Text("2 fingers: zoom / pan · tap: link the views")
                Text("Double tap: full screen")
                if state.currentCase != nil {
                    Text("Validate saves the slice you see. Next case saves everything.")
                    Text("v1 | v2: earlier predictions are for checking; edits go to the newest. "
                         + "Use v1 slice copies the slice you see. Purple marks: validated on v1.")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SegmentRow: View {
    let state: AppState
    @Binding var segment: Segment
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color(red: Double(segment.color.x), green: Double(segment.color.y), blue: Double(segment.color.z)))
                .frame(width: 18, height: 18)
            Text(segment.name)
                .font(.body.weight(selected ? .semibold : .regular))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                state.toggleVisibility(segment.id)
            } label: {
                Image(systemName: segment.visible ? "eye" : "eye.slash")
                    .foregroundStyle(segment.visible ? Color.primary : Color.secondary)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(selected ? Color.accentColor.opacity(0.28) : Color(white: 0.13), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { state.selectedSegmentID = segment.id }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(text).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
        }
    }
}
