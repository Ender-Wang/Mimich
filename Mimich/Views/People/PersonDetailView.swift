import SwiftUI

extension Notification.Name {
    static let peopleChanged = Notification.Name("peopleChanged")
    static let personThumbnailChanged = Notification.Name("personThumbnailChanged")
}

extension LibrarySession {
    func peopleChanged(hiddenID: String? = nil) {
        invalidateGrids()
        NotificationCenter.default.post(name: .peopleChanged, object: services,
                                         userInfo: hiddenID.map { ["hiddenPersonID": $0] })
    }
}

struct PersonDetailView: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.mimichTimelineChromeTop) private var timelineChromeTop
    @State var person: Person
    @State private var count: Int?
    @State private var editing = false
    @State private var merging = false
    @State private var mergeCandidate: Person?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        // As in Immich, the person's header is where they are recognised and named: the face, the name and birthday
        // edited in place, and how many photos. It scrolls away with the photos, and the toolbar shows the name
        // once it has.
        AssetGridContainer(source: .person(person.id), title: person.displayName, headerScrolls: true) {
            header.disabled(session.services.catalog != nil)
        }
        .environment(\.mimichTimelineLeadingControl, timelineChromeTop == nil || session.services.catalog != nil ? nil : AnyView(
            personMenu(compact: true).menuStyle(.button).buttonStyle(MimichControlStyle())
        ))
        .toolbar(id: mimichWindowToolbarID) {
            if session.services.catalog == nil, timelineChromeTop == nil, grid.viewerID == nil {
                ToolbarItem(id: "personMenu") { personMenu() }
            }
        }
        .task {
            if session.services.deferringCatalogRefresh {
                LibraryIndexLog.event("refresh source=personHeader deferred=true")
                return
            }
            await reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .peopleChanged, object: session.services)) { note in
            guard note.userInfo?["hiddenPersonID"] as? String != person.id else { return }
            Task { await reload(); await session.gridModel(for: .person(person.id)).reload() }
        }
        .sheet(isPresented: $editing) {
            PersonEditSheet(person: person) { person = $0; session.peopleChanged() }
        }
        .sheet(isPresented: $merging) {
            PeoplePicker(title: "Merge into \(person.displayName)", excludedID: person.id) { mergeCandidate = $0 }
        }
        .confirmationDialog("Merge People?", isPresented: Binding(get: { mergeCandidate != nil }, set: { if !$0 { mergeCandidate = nil } }), titleVisibility: .visible) {
            Button("Merge", role: .destructive) {
                guard let candidate = mergeCandidate else { return }
                mergeCandidate = nil
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        try await session.client.mergePeople(into: person.id, ids: [candidate.id])
                        session.peopleChanged()
                    } catch { report(error) }
                }
            }
        } message: {
            Text("All faces of \(mergeCandidate?.displayName ?? "this person") will move to \(person.displayName). This cannot be undone.")
        }
        .alert("People", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private var grid: AssetGridModel { session.gridModel(for: .person(person.id)) }

    private var header: some View {
        HStack(spacing: 20) {
            PersonCell(person: person, showsName: false).frame(width: 96)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    InlineEditableText(text: person.name, placeholder: "Unnamed Person", font: .largeTitle.bold(), enabled: !busy) { name in
                        update(PersonEdit(name: name))
                    }
                    .timelineTitle()
                    if person.isFavorite == true {
                        Image(systemName: "heart.fill").foregroundStyle(.red).accessibilityLabel("Favorite")
                    }
                }
                HStack(spacing: 6) {
                    if let count { Text("\(count) photos and videos") }
                    if let birthday = person.birthday {
                        let age = Calendar.current.dateComponents([.year], from: birthday, to: .now).year ?? 0
                        if count != nil { Text(verbatim: "·") }
                        Button("\(birthday.formatted(date: .abbreviated, time: .omitted)) · Age \(age)") { editing = true }
                            .buttonStyle(.plain)
                            .mimichLabelHover()
                            .help("Edit Name and Birthday…")
                    } else {
                        if count != nil { Text(verbatim: "·") }
                        Button("Add Birthday") { editing = true }.buttonStyle(.link)
                            .mimichLabelHover()
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
    }

    /// The person's actions, in a toolbar menu of their own beside the photos' controls: what Immich puts in its
    /// person page's menu.
    private func personMenu(compact: Bool = false) -> some View {
        Menu {
            Button("Edit Name and Birthday…") { editing = true }
            Button("Use as Face Photo") { useAsFacePhoto() }
                .disabled(grid.selection.count != 1)
            Divider()
            Button(person.isFavorite == true ? "Unfavorite Person" : "Favorite Person") {
                update(PersonEdit(isFavorite: person.isFavorite != true))
            }
            Button(person.isHidden ? "Unhide Person" : "Hide Person") {
                update(PersonEdit(isHidden: !person.isHidden))
            }
            Divider()
            Button("Merge with Another Person…") { merging = true }
        } label: {
            if compact {
                MimichToolbarIcon(title: "Person", symbol: "person.crop.circle")
            } else {
                Label("Person", systemImage: "person.crop.circle")
            }
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("Person")
        .help("Person")
        .disabled(busy)
    }

    /// The selected photo becomes the person's face, as the viewer's face tools do it.
    private func useAsFacePhoto() {
        guard grid.selection.count == 1, let assetID = grid.selection.first else { return }
        let personID = person.id
        busy = true
        Task {
            defer { busy = false }
            do {
                let previous = try? await session.client.data(for: session.client.personThumbnailRequest(personID))
                person = try await session.client.editPerson(personID, PersonEdit(featureFaceAssetId: assetID))
                session.pipeline.invalidatePerson(personID)
                NotificationCenter.default.post(name: .personThumbnailChanged, object: session.services, userInfo: ["personID": personID])
                await session.pipeline.refreshPersonThumbnail(personID, replacing: previous)
                NotificationCenter.default.post(name: .personThumbnailChanged, object: session.services, userInfo: ["personID": personID])
            } catch { report(error) }
        }
    }

    private func update(_ edit: PersonEdit) {
        busy = true
        Task {
            defer { busy = false }
            do {
                person = try await session.client.editPerson(person.id, edit)
                session.peopleChanged(hiddenID: edit.isHidden == true ? person.id : nil)
            } catch { report(error) }
        }
    }
    private func reload() async {
        do {
            person = try await session.client.person(person.id)
            session.services.catalogRefreshSucceeded()
            count = try await session.client.personStatistics(person.id).assets
        } catch {
            guard !Task.isCancelled, !error.isCancellation else { return }
            // The directory already supplied the header. Keep it on a transport failure.
            if !session.services.catalogRefreshFailed(error) { report(error) }
        }
    }
    private func report(_ error: Error) { session.handle(error); self.error = error.localizedDescription }
}

struct PersonEditSheet: View {
    @Environment(LibrarySession.self) private var session
    @Environment(\.dismiss) private var dismiss
    let person: Person
    let saved: (Person) -> Void
    @State private var name = ""
    @State private var birthday = Date.now
    @State private var hasBirthday = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Edit Person").font(.headline)
            TextField("Name", text: $name)
            Toggle("Birthday", isOn: $hasBirthday.animation(.smooth(duration: 0.25)))
                .mimichRowHover()
            if hasBirthday {
                DatePicker("Date of Birth", selection: $birthday, in: ...Date.now, displayedComponents: .date)
                    .mimichPickerHover()
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let edit = PersonEdit(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  birthDate: hasBirthday ? Person.birthdayFormatter.string(from: birthday) : nil,
                                                  clearBirthDate: !hasBirthday)
                            saved(try await session.client.editPerson(person.id, edit))
                            dismiss()
                        } catch { session.handle(error); self.error = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction)
            }.disabled(busy)
        }
        .padding(24).frame(width: 380)
        .onAppear { name = person.name; birthday = person.birthday ?? .now; hasBirthday = person.birthday != nil }
    }
}

struct InspectorPeopleList: View {
    @Environment(LibrarySession.self) private var session
    let people: [AssetPerson]
    @State private var selected: Person?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if people.isEmpty { Text("No people").foregroundStyle(.secondary) }
            ForEach(people) { person in
                Button {
                    Task {
                        do { selected = try await session.client.person(person.id) }
                        catch { session.handle(error); self.error = error.localizedDescription }
                    }
                } label: { Label(person.name.isEmpty ? "Unnamed Person" : person.name, systemImage: "person.crop.circle") }
                    .buttonStyle(.link)
                    .mimichLabelHover()
            }
        }
        .alert("People", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .sheet(item: $selected) { person in
            NavigationStack {
                PersonDetailView(person: person)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selected = nil } } }
            }.frame(minWidth: 850, minHeight: 650)
        }
    }
}
