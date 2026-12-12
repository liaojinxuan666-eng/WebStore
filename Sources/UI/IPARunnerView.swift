import SwiftUI
import UIKit

public struct IPARunnerView: View {
    @ObservedObject public var session: IPARuntimeSession
    public let onClose: () -> Void

    @State private var showConsole = false
    @State private var showMenu = false

    public init(session: IPARuntimeSession, onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            if let vc = session.mountedViewController {
                MountedUIViewControllerView(viewController: vc)
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 14) {
                    ProgressView()
                        .scaleEffect(1.2)
                    Text("正在通过 WebKit WASM JIT 启动 \(session.manifest.name)…")
                        .font(.headline)
                    if let last = session.logs.last {
                        Text(last)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemBackground))
            }

            HStack(spacing: 8) {
                Button {
                    showConsole = true
                } label: {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 38, height: 38)
                        .background(.ultraThinMaterial, in: Circle())
                }
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }
            .padding(.top, 10)
            .padding(.trailing, 14)
        }
        .sheet(isPresented: $showConsole) {
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(session.logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding()
                }
                .navigationTitle("IPA 运行时日志")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { showConsole = false }
                    }
                }
            }
        }
    }
}

private struct MountedUIViewControllerView: UIViewControllerRepresentable {
    let viewController: UIViewController

    func makeUIViewController(context: Context) -> UIViewController {
        viewController
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
