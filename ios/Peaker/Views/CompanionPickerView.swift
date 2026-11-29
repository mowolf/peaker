import Contacts
import ContactsUI
import PeakerKit
import SwiftUI
import UIKit

/// Add companions to an entry: people from earlier entries, from Contacts, or a typed name. Stays open to add
/// several; tapping a checked person removes them again.
struct CompanionPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Binding var companions: [String]
    @State private var query = ""
    @State private var showsContacts = false
    /// Everyone in the peak book, captured when the picker opens (so rows don't jump while adding).
    @State private var known: [String] = []

    var body: some View {
        NavigationStack {
            List {
                let typed = Companions.clean(query)
                if !typed.isEmpty && !Companions.contains(known + companions, typed) {
                    Section {
                        Button {
                            add(typed)
                            query = ""
                        } label: {
                            Label("Add “\(typed)”", systemImage: "plus.circle")
                        }
                    }
                }
                if typed.isEmpty {
                    Section {
                        Button("Choose from Contacts", systemImage: "person.crop.circle") { showsContacts = true }
                    }
                }
                let people = typed.isEmpty ? known : Companions.suggestions(known, matching: typed, excluding: [])
                if !people.isEmpty {
                    Section("From your peak book") {
                        ForEach(people, id: \.self) { row($0) }
                    }
                } else if known.isEmpty && typed.isEmpty {
                    Section {
                    } footer: {
                        Text("People you add show up here for the next entries.")
                    }
                }
                let others = companions.filter { !Companions.contains(known, $0) }
                if typed.isEmpty && !others.isEmpty {
                    Section("Added") {
                        ForEach(others, id: \.self) { row($0) }
                    }
                }
            }
            .navigationTitle("Add companion")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name")
            .autocorrectionDisabled()
            .onSubmit(of: .search) {
                let typed = Companions.clean(query)
                guard !typed.isEmpty else { return }
                add(known.first { Companions.contains([$0], typed) } ?? typed)
                query = ""
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .background {
                ContactPicker(isPresented: $showsContacts) { names in names.forEach(add) }
            }
            .onAppear { known = model.peakBook.knownCompanions }
        }
    }

    private func row(_ name: String) -> some View {
        let isAdded = Companions.contains(companions, name)
        return Button {
            if isAdded {
                companions.removeAll { Companions.contains([$0], name) }
            } else {
                add(name)
            }
        } label: {
            HStack {
                Label(name, systemImage: "person.fill").foregroundStyle(.primary)
                Spacer()
                if isAdded {
                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isAdded ? .isSelected : [])
    }

    private func add(_ name: String) {
        let name = Companions.clean(name)
        guard !name.isEmpty, !Companions.contains(companions, name) else { return }
        companions.append(name)
    }
}

/// The system contact picker (no Contacts permission needed: it runs outside the app and returns only the
/// people picked). Presented from an empty view controller, since wrapping it directly in a SwiftUI sheet
/// doesn't work.
private struct ContactPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onPick: ([String]) -> Void

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        context.coordinator.parent = self
        guard isPresented, host.presentedViewController == nil else { return }
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        host.present(picker, animated: true)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, CNContactPickerDelegate {
        var parent: ContactPicker

        init(parent: ContactPicker) { self.parent = parent }

        /// Implementing the multiple-contacts variant lets the user check several people at once.
        nonisolated func contactPicker(_ picker: CNContactPickerViewController, didSelect contacts: [CNContact]) {
            let names = contacts.compactMap(Self.name)
            MainActor.assumeIsolated {
                parent.isPresented = false
                parent.onPick(names)
            }
        }

        nonisolated func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            MainActor.assumeIsolated { parent.isPresented = false }
        }

        /// Full name in the user's preferred order; else nickname or company. Only reads fetched keys (reading
        /// any other raises an exception).
        private nonisolated static func name(_ contact: CNContact) -> String? {
            func value(_ key: String, _ read: (CNContact) -> String) -> String {
                contact.isKeyAvailable(key) ? read(contact) : ""
            }
            let formatterKeys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]
            let candidates = [
                contact.areKeysAvailable(formatterKeys) ? CNContactFormatter.string(from: contact, style: .fullName) ?? "" : "",
                [value(CNContactGivenNameKey, \.givenName), value(CNContactFamilyNameKey, \.familyName)]
                    .filter { !$0.isEmpty }.joined(separator: " "),
                value(CNContactNicknameKey, \.nickname),
                value(CNContactOrganizationNameKey, \.organizationName),
            ]
            return candidates.map(Companions.clean).first { !$0.isEmpty }
        }
    }
}
