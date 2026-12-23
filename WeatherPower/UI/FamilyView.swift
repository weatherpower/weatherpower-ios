import SwiftUI
import UIKit

/// Family at a glance on Today: who's under a warning, recent "I'm safe" check-ins, and an I'm safe button when you're under one.
struct FamilyCard: View {
    @ObservedObject var circle = FamilyCircle.shared
    @ObservedObject var account = Account.shared
    let underWarning: Bool
    let open: () -> Void
    @State private var busy = false
    @State private var msg: String?

    private struct Who { let name, town: String; let warning: String?; let unavailable: Bool }

    var body: some View {
        let now = Date(), me = account.session?.uid
        let info = circle.info
        let people = (info?.members ?? []).filter { $0.uid != me }.map {
            Who(name: $0.name, town: $0.place?.name ?? "", warning: $0.warnings.first { $0.ends > now }?.event, unavailable: $0.place == nil || $0.warningsUnavailable)
        } + circle.family.map { Who(name: $0.who, town: $0.place.name, warning: $0.warnings.first { $0.ends > now }?.event, unavailable: $0.warningsUnavailable) }
        let warned = people.filter { $0.warning != nil }
        let unavailable = people.filter(\.unavailable)
        let checkins = (info?.members ?? []).filter { $0.uid != me && $0.safeAt > 0 && now.timeIntervalSince1970 * 1000 - $0.safeAt < 6 * 3_600_000 }
        Button(action: open) {
            GlassCard {
                HStack(spacing: 10) {
                    Image(systemName: "person.2.fill").foregroundStyle(warned.isEmpty ? Wp.text2 : Wp.caution)
                    Text(warned.count == 1 ? "\(warned[0].name) is under a warning" : warned.count > 1 ? "\(warned.count) of your people are under warnings"
                         : people.isEmpty ? (info?.name ?? "Family") : !unavailable.isEmpty ? "Family warnings unavailable" : "Family: all clear")
                        .font(.body.weight(.medium)).foregroundStyle(warned.isEmpty ? Wp.text : Wp.caution)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Wp.text3)
                }
                ForEach(Array(warned.enumerated()), id: \.offset) { _, w in
                    Text("\(w.name): \(w.warning!)" + (w.town.isEmpty ? "" : " in \(w.town)")).font(.subheadline).foregroundStyle(Wp.alertColor(w.warning!))
                }
                if (warned.isEmpty && !people.isEmpty) || !unavailable.isEmpty {
                    Text(unavailable.isEmpty ? "No warnings for " + people.map(\.name).joined(separator: ", ")
                         : "Couldn’t verify current warnings for " + unavailable.map(\.name).joined(separator: ", "))
                        .font(.caption).foregroundStyle(Wp.text2).lineLimit(2)
                }
                if people.isEmpty, let i = info { Text("Share code \(i.code) so family can join.").font(.caption).foregroundStyle(Wp.text2) }
                ForEach(checkins) { m in
                    Text("\(m.name) checked in safe at \(Fmt.time(Date(timeIntervalSince1970: m.safeAt / 1000)))" + (m.safeNote.isEmpty ? "" : ": “\(m.safeNote)”"))
                        .font(.caption).foregroundStyle(Wp.good)
                }
                if info != nil && underWarning {
                    Button(msg ?? "I'm safe") {
                        busy = true
                        Task {
                            do { try await FamilyCircle.shared.safe(note: ""); msg = "Sent" } catch { msg = error.localizedDescription }
                            busy = false
                        }
                    }.buttonStyle(PrimaryButtonStyle()).disabled(busy)
                }
            }
        }.buttonStyle(.plain)
    }
}

/// Family circle (shared, needs an account) and family places (this phone only).
struct FamilyView: View {
    @ObservedObject var circle = FamilyCircle.shared
    @ObservedObject var account = Account.shared
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var msg: String?
    @State private var msgOk = false
    @State private var myName = ""
    @State private var circleName = ""
    @State private var code = ""
    @State private var note = ""
    @State private var adding = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("See warnings where your people are, and let them know you're safe after a storm.").foregroundStyle(Wp.text2)
                    if let m = msg { Text(m).foregroundStyle(msgOk ? Wp.good : Color.red) }
                }
                Section("Family circle") { circleSection }
                Section {
                    ForEach(circle.family) { f in
                        let w = f.warnings.first { $0.ends > Date() }
                        HStack {
                            Image(systemName: "heart.fill").foregroundStyle(Wp.accentText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.who).foregroundStyle(Wp.text)
                                Text([f.place.label, w?.event, f.warningsUnavailable ? "Warnings unavailable" : nil].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(w.map { Wp.alertColor($0.event) } ?? Wp.text2)
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { circle.removeFamily(f.id) } }
                    }
                    if adding { AddFamily { adding = false } } else {
                        Button { adding = true } label: { Label("Add a person", systemImage: "plus") }
                    }
                } header: { Text("Family places") } footer: {
                    Text("Places for people who don't use WeatherPower. They stay on this phone, and the app checks them for warnings. Swipe to remove.")
                }
            }
            .scrollContentBackground(.hidden).background(Wp.ground)
            .navigationTitle("Family").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task(id: account.session?.uid ?? "-") {
            if myName.isEmpty { myName = String((account.session?.name ?? "").split(separator: " ").first ?? "") }
            await circle.sync(); await circle.refreshWarnings()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                await circle.sync(); await circle.refreshWarnings()
            }
        }
    }

    private func run(_ block: @escaping () async throws -> String?) {
        guard !busy else { return }
        busy = true; msg = nil; msgOk = false
        Task {
            do { if let ok = try await block() { msg = ok; msgOk = true } }
            catch { msg = error.localizedDescription; msgOk = false }
            busy = false
        }
    }

    @ViewBuilder private var circleSection: some View {
        if account.session == nil {
            Text("A circle lets family see each other's town, warnings there, and \"I'm safe\" check-ins. Everyone in it needs a WeatherPower account. Sign in from More.")
                .font(.subheadline).foregroundStyle(Wp.text2)
        } else if let i = circle.info {
            VStack(alignment: .leading, spacing: 4) {
                Text(i.name).font(.headline).foregroundStyle(Wp.text)
                HStack {
                    Text("Code").foregroundStyle(Wp.text2)
                    Text(i.code).font(.title3.weight(.semibold)).kerning(2).foregroundStyle(Wp.accentText).textSelection(.enabled)
                    Spacer()
                    ShareLink(item: "Join my family circle on WeatherPower so we can see warnings where each other are. Open WeatherPower > Today > Family and enter code \(i.code).") {
                        Text("Share")
                    }
                }
            }
            ForEach(i.members) { m in
                let w = m.warnings.first { $0.ends > Date() }
                let safeRecent = m.safeAt > 0 && Date().timeIntervalSince1970 * 1000 - m.safeAt < 12 * 3_600_000
                HStack(spacing: 12) {
                    Text(String(m.name.prefix(1)).uppercased()).font(.body.weight(.medium)).foregroundStyle(Wp.onAccentContainer)
                        .frame(width: 36, height: 36).background(Wp.accentContainer, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.name + (m.uid == account.session?.uid ? " (you)" : "")).foregroundStyle(Wp.text)
                        let line = [m.place?.label, w?.event, m.warningsUnavailable ? "Warnings unavailable" : nil].compactMap { $0 }.joined(separator: " · ")
                        Text(line.isEmpty ? "Town not shared yet" : line).font(.caption).foregroundStyle(w.map { Wp.alertColor($0.event) } ?? Wp.text2)
                        if safeRecent {
                            Text("Safe at \(Fmt.time(Date(timeIntervalSince1970: m.safeAt / 1000)))" + (m.safeNote.isEmpty ? "" : ": “\(m.safeNote)”")).font(.caption).foregroundStyle(Wp.good)
                        }
                    }
                    Spacer()
                    if let w { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Wp.alertColor(w.event)) }
                    else if !m.warningsUnavailable && m.place != nil { Image(systemName: "checkmark").foregroundStyle(Wp.good) }
                }
            }
            TextField("Note (optional), like \"In the shelter, all good\"", text: $note).onChange(of: note) { _, v in if v.count > 80 { note = String(v.prefix(80)) } }
            Button(busy ? "Sending…" : "I'm safe") {
                run { try await circle.safe(note: note); note = ""; return "Sent. Your circle sees it now in the app, or on their next check." }
            }.buttonStyle(PrimaryButtonStyle()).disabled(busy)
            Text("Members see your town, rounded to about a mile, never your exact spot.").font(.caption).foregroundStyle(Wp.text2)
            Button("Leave circle", role: .destructive) { run { try await circle.leave(); return nil } }
        } else {
            TextField("Your name in the circle", text: $myName)
            VStack(alignment: .leading, spacing: 8) {
                Text("Start a new circle").font(.headline).foregroundStyle(Wp.text)
                TextField("Circle name, like Smith family", text: $circleName).textFieldStyle(.roundedBorder)
                Button(busy ? "Working…" : "Start circle") {
                    run { try await circle.create(name: circleName, me: myName.isEmpty ? "Me" : myName); return nil }
                }.buttonStyle(PrimaryButtonStyle()).disabled(busy)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Or join one").font(.headline).foregroundStyle(Wp.text)
                TextField("6-letter code", text: $code).textFieldStyle(.roundedBorder).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .onChange(of: code) { _, v in let c = String(FamilyCircle.cleanCode(v).prefix(6)); if c != v { code = c } }
                Button("Join circle") { run { try await circle.join(code, me: myName.isEmpty ? "Me" : myName); return nil } }
                    .disabled(busy || code.count != 6)
            }
        }
    }
}

private struct AddFamily: View {
    let done: () -> Void
    @State private var who = ""
    @State private var q = ""
    @State private var results: [Place] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name, like Mom or Grandpa", text: $who).textFieldStyle(.roundedBorder)
            TextField("Their town or ZIP", text: $q).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            ForEach(results.prefix(5)) { p in
                Button {
                    FamilyCircle.shared.addFamily(who: who, place: p); done()
                } label: { Label(p.label, systemImage: "mappin").foregroundStyle(Wp.text) }.buttonStyle(.plain).padding(.vertical, 4)
            }
            Button("Cancel", action: done).foregroundStyle(Wp.accentText).buttonStyle(.plain)
        }
        .task(id: q) {
            let t = q.trimmingCharacters(in: .whitespaces)
            guard t.count >= 2 else { results = []; return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            results = await Weather.search(t)
        }
    }
}
