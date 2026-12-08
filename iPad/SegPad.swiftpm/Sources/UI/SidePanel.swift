import SwiftUI

/// Segments and tools, in the order they are used: pick a segment, pick a tool, tune it.
struct SidePanel: View {
    @Bindable var state: AppState
    @State private var confirmClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                segmentsSection
                toolsSection
                optionsSection
                maskingSection
                cleanupSection
                displaySection
            }
            .padding(14)
        }
        .background(Color(white: 0.08))
        .confirmationDialog("Clear all voxels of this segment?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear segment", role: .destructive) { state.clearSelectedSegment() }
        }
    }

    // MARK: Segments

    private var segmentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("Segments")
                Spacer()
                Button { state.addSegment() } label: {
                    Label("Add", systemImage: "plus.circle.fill").font(.subheadline.weight(.semibold))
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
            SectionTitle("Tools")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(Tool.allCases) { t in
                    Button {
                        state.select(tool: t)
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: t.systemImage).font(.title2)
                            Text(t.title).font(.caption.weight(.medium))
                        }
                        .frame(maxWidth: .infinity, minHeight: 62)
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
            EmptyView()
        case .fill:
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Fill")
                LabeledSlider(title: "Tolerance", value: $state.fillTolerance, range: 0.01...0.5,
                              text: "\(Int(state.fillTolerance * 100))% of window")
                Toggle("Fill in 3D", isOn: $state.fill3D)
            }
        case .threshold:
            thresholdOptions
            brushOptions
        }
    }

    private var brushOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Brush")
            LabeledSlider(title: "Size",
                          value: Binding(get: { log(state.brushRadiusMM / 0.5) / log(60) },
                                         set: { state.brushRadiusMM = 0.5 * pow(60, $0) }),
                          range: 0...1,
                          text: String(format: "%.1f mm", state.brushRadiusMM))
            HStack(spacing: 8) {
                ForEach([1.0, 3.0, 6.0, 12.0], id: \.self) { r in
                    Button(String(format: "%.0f", r)) { state.brushRadiusMM = r }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Text("mm").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Pencil pressure sets size", isOn: $state.pressureSizing)
            Toggle("Sphere brush (3D)", isOn: $state.sphereBrush)
        }
    }

    private var thresholdOptions: some View {
        let lo = state.volume?.minValue ?? 0
        let hi = max(state.volume?.maxValue ?? 1, lo + 1)
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Threshold")
            LabeledSlider(title: "Min", value: Binding(get: { Double(state.thresholdLow) },
                                                     set: { state.thresholdLow = Float($0); state.invalidate() }),
                          range: Double(lo)...Double(hi), text: String(format: "%.0f", state.thresholdLow))
            LabeledSlider(title: "Max", value: Binding(get: { Double(state.thresholdHigh) },
                                                     set: { state.thresholdHigh = Float($0); state.invalidate() }),
                          range: Double(lo)...Double(hi), text: String(format: "%.0f", state.thresholdHigh))
            HStack {
                Button("From crosshair") { state.useCursorIntensityForThreshold() }
                    .buttonStyle(.bordered)
                Spacer()
                Button("Apply to volume") { state.applyThreshold() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
    }

    // MARK: Masking / cleanup / display

    private var maskingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Masking")
            Toggle("Overwrite other segments", isOn: $state.overwriteOthers)
            Toggle("Edit only inside threshold range", isOn: Binding(
                get: { state.useRangeAsMask }, set: { state.useRangeAsMask = $0; state.invalidate() }))
        }
    }

    private var cleanupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Clean up")
            HStack {
                Button("Keep largest island") { state.keepLargestIsland() }
                Spacer()
                Button("Clear", role: .destructive) { confirmClear = true }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var displaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Display")
            LabeledSlider(title: "Fill opacity",
                          value: Binding(get: { Double(state.fillOpacity) },
                                         set: { state.fillOpacity = Float($0); state.invalidate() }),
                          range: 0...1, text: "\(Int(state.fillOpacity * 100))%")
        }
    }
}

struct SegmentRow: View {
    let state: AppState
    @Binding var segment: Segment
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            ColorPicker("", selection: Binding(
                get: { Color(red: Double(segment.color.x), green: Double(segment.color.y), blue: Double(segment.color.z)) },
                set: { state.setColor(segment.id, $0) }), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 30)
            TextField("Name", text: $segment.name)
                .textFieldStyle(.plain)
                .font(.body.weight(selected ? .semibold : .regular))
                .submitLabel(.done)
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
        .contextMenu {
            Button { state.selectedSegmentID = segment.id } label: { Label("Select", systemImage: "checkmark.circle") }
            Button(role: .destructive) { state.deleteSegment(segment.id) } label: { Label("Delete", systemImage: "trash") }
        }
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
