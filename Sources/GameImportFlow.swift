import SwiftUI

/// Both the system picker and the local Documents browser use the same password flow.
@MainActor
final class GameImportFlow: ObservableObject {
    struct PasswordRequest: Identifiable {
        let id = UUID()
        let url: URL
    }

    @Published var request: PasswordRequest?
    @Published var error: String?
    @Published var passwordError: String?
    private var accessingURL: URL?

    func begin(_ url: URL, store: GameStore, onSuccess: @escaping () -> Void) {
        guard !store.isImporting else { return }
        endAccess()
        if url.startAccessingSecurityScopedResource() { accessingURL = url }
        attempt(url, password: nil, store: store, onSuccess: onSuccess)
    }

    func retry(_ password: String, store: GameStore, onSuccess: @escaping () -> Void) {
        guard let request, !store.isImporting else { return }
        attempt(request.url, password: password, store: store, onSuccess: onSuccess)
    }

    func cancel() {
        request = nil
        passwordError = nil
        endAccess()
    }

    private func endAccess() {
        accessingURL?.stopAccessingSecurityScopedResource()
        accessingURL = nil
    }

    private func attempt(_ url: URL, password: String?, store: GameStore,
                         onSuccess: @escaping () -> Void) {
        Task {
            do {
                _ = try await store.importArchiveAsync(from: url, displayName: url.lastPathComponent,
                                                       password: password)
                cancel()
                onSuccess()
            } catch ImportError.passwordRequired {
                if request == nil { request = PasswordRequest(url: url) }
                passwordError = nil
            } catch ImportError.wrongPassword {
                if request == nil { request = PasswordRequest(url: url) }
                passwordError = ImportError.wrongPassword.localizedDescription
            } catch {
                cancel()
                self.error = error.localizedDescription
            }
        }
    }
}

struct GameImportPasswordView: View {
    @ObservedObject var flow: GameImportFlow
    @ObservedObject var store: GameStore
    let request: GameImportFlow.PasswordRequest
    let onSuccess: () -> Void
    @State private var password = ""

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Text(request.url.lastPathComponent)
                    SecureField("解压密码", text: $password)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .disabled(store.isImporting)
                    if let error = flow.passwordError {
                        Text(error).foregroundColor(.red)
                    }
                } header: {
                    Text("加密压缩包")
                }
                Button {
                    let submitted = password
                    password = ""
                    flow.retry(submitted, store: store, onSuccess: onSuccess)
                } label: {
                    if store.isImporting { ProgressView() }
                    else { Text("解压并导入") }
                }
                .disabled(password.isEmpty || store.isImporting)
            }
            .navigationTitle("输入解压密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { flow.cancel() }.disabled(store.isImporting)
                }
            }
        }
        .interactiveDismissDisabled()
    }
}
