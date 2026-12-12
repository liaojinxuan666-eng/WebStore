import Foundation
import SwiftUI

/// JSON-serializable declarative node tree rendered into 100% real SwiftUI views.
public struct SwiftUINode: Codable, Identifiable {
    public var id: String
    public var type: String
    public var title: String?
    public var subtitle: String?
    public var text: String?
    public var placeholder: String?
    public var icon: String?
    public var style: String?
    public var color: String?
    public var action: String?
    public var onChange: String?
    public var boolValue: Bool?
    public var doubleValue: Double?
    public var minValue: Double?
    public var maxValue: Double?
    public var spacing: Double?
    public var padding: Double?
    public var children: [SwiftUINode]?

    enum CodingKeys: String, CodingKey {
        case id, type, title, subtitle, text, placeholder, icon, style, color
        case action, onChange, boolValue, doubleValue, minValue, maxValue, spacing, padding, children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.type = (try? c.decode(String.self, forKey: .type)) ?? "text"
        self.title = try? c.decode(String.self, forKey: .title)
        self.subtitle = try? c.decode(String.self, forKey: .subtitle)
        self.text = try? c.decode(String.self, forKey: .text)
        self.placeholder = try? c.decode(String.self, forKey: .placeholder)
        self.icon = try? c.decode(String.self, forKey: .icon)
        self.style = try? c.decode(String.self, forKey: .style)
        self.color = try? c.decode(String.self, forKey: .color)
        self.action = try? c.decode(String.self, forKey: .action)
        self.onChange = try? c.decode(String.self, forKey: .onChange)
        self.boolValue = try? c.decode(Bool.self, forKey: .boolValue)
        self.doubleValue = try? c.decode(Double.self, forKey: .doubleValue)
        self.minValue = try? c.decode(Double.self, forKey: .minValue)
        self.maxValue = try? c.decode(Double.self, forKey: .maxValue)
        self.spacing = try? c.decode(Double.self, forKey: .spacing)
        self.padding = try? c.decode(Double.self, forKey: .padding)
        self.children = try? c.decode([SwiftUINode].self, forKey: .children)
    }
}

@MainActor
public final class SwiftUIRuntimeState: ObservableObject {
    @Published public var rootNode: SwiftUINode?
    @Published public var sheetNode: SwiftUINode?
    @Published public var isSheetPresented: Bool = false

    @Published public var toggleValues: [String: Bool] = [:]
    @Published public var sliderValues: [String: Double] = [:]
    @Published public var textValues: [String: String] = [:]

    public var onEvent: ((String, [String: Any]) -> Void)?

    public init() {}

    public func updateRoot(from jsonObject: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: jsonObject)
        let node = try JSONDecoder().decode(SwiftUINode.self, from: data)
        seedState(from: node)
        self.rootNode = node
    }

    public func presentSheet(from jsonObject: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: jsonObject)
        let node = try JSONDecoder().decode(SwiftUINode.self, from: data)
        seedState(from: node)
        self.sheetNode = node
        self.isSheetPresented = true
    }

    public func dismissSheet() {
        self.isSheetPresented = false
    }

    private func seedState(from node: SwiftUINode) {
        if node.type == "toggle", let val = node.boolValue {
            toggleValues[node.id] = val
        }
        if node.type == "slider", let val = node.doubleValue {
            sliderValues[node.id] = val
        }
        if node.type == "textfield", let val = node.text {
            if textValues[node.id] == nil {
                textValues[node.id] = val
            }
        }
        node.children?.forEach { seedState(from: $0) }
    }
}

public struct DynamicSwiftUIRenderer: View {
    public let node: SwiftUINode
    @ObservedObject public var state: SwiftUIRuntimeState

    public init(node: SwiftUINode, state: SwiftUIRuntimeState) {
        self.node = node
        self.state = state
    }

    public var body: some View {
        renderNode(node)
    }

    private func renderNode(_ n: SwiftUINode) -> AnyView {
        switch n.type.lowercased() {
        case "navstack":
            return AnyView(
                NavigationStack {
                    Group {
                        if let children = n.children, children.count == 1 {
                            DynamicSwiftUIRenderer(node: children[0], state: state)
                        } else {
                            VStack(spacing: n.spacing ?? 12) {
                                ForEach(n.children ?? []) { child in
                                    DynamicSwiftUIRenderer(node: child, state: state)
                                }
                            }
                        }
                    }
                    .navigationTitle(n.title ?? "")
                }
            )

        case "list":
            return AnyView(
                List {
                    ForEach(n.children ?? []) { child in
                        DynamicSwiftUIRenderer(node: child, state: state)
                    }
                }
                .listStyle(.insetGrouped)
            )

        case "form":
            return AnyView(
                Form {
                    ForEach(n.children ?? []) { child in
                        DynamicSwiftUIRenderer(node: child, state: state)
                    }
                }
            )

        case "section":
            return AnyView(
                Section {
                    ForEach(n.children ?? []) { child in
                        DynamicSwiftUIRenderer(node: child, state: state)
                    }
                } header: {
                    if let title = n.title { Text(title) }
                } footer: {
                    if let sub = n.subtitle { Text(sub) }
                }
            )

        case "scroll":
            return AnyView(
                ScrollView {
                    VStack(alignment: .leading, spacing: n.spacing ?? 14) {
                        ForEach(n.children ?? []) { child in
                            DynamicSwiftUIRenderer(node: child, state: state)
                        }
                    }
                    .padding(n.padding ?? 16)
                }
            )

        case "vstack":
            return AnyView(
                VStack(alignment: .leading, spacing: n.spacing ?? 10) {
                    ForEach(n.children ?? []) { child in
                        DynamicSwiftUIRenderer(node: child, state: state)
                    }
                }
                .padding(n.padding ?? 0)
            )

        case "hstack":
            return AnyView(
                HStack(spacing: n.spacing ?? 10) {
                    ForEach(n.children ?? []) { child in
                        DynamicSwiftUIRenderer(node: child, state: state)
                    }
                }
                .padding(n.padding ?? 0)
            )

        case "card":
            return AnyView(
                VStack(alignment: .leading, spacing: n.spacing ?? 8) {
                    ForEach(n.children ?? []) { child in
                        DynamicSwiftUIRenderer(node: child, state: state)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(n.padding ?? 16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            )

        case "text":
            return AnyView(
                Text(n.text ?? n.title ?? "")
                    .font(fontForStyle(n.style))
                    .foregroundStyle(colorForHex(n.color) ?? .primary)
            )

        case "button":
            let tintColor = colorForHex(n.color) ?? .accentColor
            let btn = Button {
                if let act = n.action {
                    state.onEvent?(act, ["id": n.id, "title": n.title ?? ""])
                }
            } label: {
                HStack(spacing: 8) {
                    if let icon = n.icon {
                        Image(systemName: icon)
                    }
                    Text(n.title ?? n.text ?? "按钮")
                }
                .frame(maxWidth: n.style == "prominent" ? .infinity : nil)
            }
            if n.style == "prominent" {
                return AnyView(btn.buttonStyle(.borderedProminent).tint(tintColor))
            } else if n.style == "bordered" {
                return AnyView(btn.buttonStyle(.bordered).tint(tintColor))
            } else {
                return AnyView(btn.tint(tintColor))
            }

        case "toggle":
            let binding = Binding<Bool>(
                get: { state.toggleValues[n.id] ?? n.boolValue ?? false },
                set: { newVal in
                    state.toggleValues[n.id] = newVal
                    if let ev = n.onChange {
                        state.onEvent?(ev, ["id": n.id, "value": newVal])
                    }
                }
            )
            return AnyView(Toggle(n.title ?? "开关", isOn: binding))

        case "slider":
            let minV = n.minValue ?? 0
            let maxV = n.maxValue ?? 100
            let binding = Binding<Double>(
                get: { state.sliderValues[n.id] ?? n.doubleValue ?? minV },
                set: { newVal in
                    state.sliderValues[n.id] = newVal
                    if let ev = n.onChange {
                        state.onEvent?(ev, ["id": n.id, "value": newVal])
                    }
                }
            )
            return AnyView(
                VStack(alignment: .leading, spacing: 4) {
                    if let title = n.title {
                        HStack {
                            Text(title)
                            Spacer()
                            Text(String(format: "%.1f", binding.wrappedValue))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    Slider(value: binding, in: minV...maxV)
                }
            )

        case "textfield":
            let binding = Binding<String>(
                get: { state.textValues[n.id] ?? n.text ?? "" },
                set: { newVal in
                    state.textValues[n.id] = newVal
                    if let ev = n.onChange {
                        state.onEvent?(ev, ["id": n.id, "value": newVal])
                    }
                }
            )
            return AnyView(
                TextField(n.placeholder ?? n.title ?? "请输入…", text: binding)
                    .textFieldStyle(.roundedBorder)
            )

        case "image":
            return AnyView(
                Image(systemName: n.icon ?? "sparkles")
                    .font(fontForStyle(n.style))
                    .foregroundStyle(colorForHex(n.color) ?? .accentColor)
            )

        case "progress":
            if let val = n.doubleValue {
                return AnyView(ProgressView(value: val, total: n.maxValue ?? 1.0))
            }
            return AnyView(ProgressView())

        case "divider":
            return AnyView(Divider())

        case "spacer":
            return AnyView(Spacer())

        default:
            return AnyView(EmptyView())
        }
    }

    private func fontForStyle(_ style: String?) -> Font {
        switch style?.lowercased() {
        case "largetitle": return .largeTitle.bold()
        case "title": return .title.bold()
        case "title2": return .title2.bold()
        case "title3": return .title3.semibold()
        case "headline": return .headline
        case "subheadline": return .subheadline
        case "caption": return .caption
        case "mono": return .system(.body, design: .monospaced)
        default: return .body
        }
    }

    private func colorForHex(_ hex: String?) -> Color? {
        guard let hex else { return nil }
        switch hex.lowercased() {
        case "red": return .red
        case "green": return .green
        case "blue": return .blue
        case "orange": return .orange
        case "purple": return .purple
        case "secondary": return .secondary
        default: return Color(hex: hex)
        }
    }
}

private extension Font {
    func semibold() -> Font { weight(.semibold) }
}
