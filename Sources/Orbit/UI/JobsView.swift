import SwiftUI
import OrbitAI

struct JobsView: View {
    @EnvironmentObject var jobs: JobsModel
    @State private var section = "profile"
    @State private var search = ""
    @State private var newQ = ""
    @State private var newA = ""
    @State private var editing: UUID?
    @State private var editText = ""
    @State private var editBasics = false
    @State private var confirmErase = false
    @State private var dropHover = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !jobs.data.hasProfile {
                    onboarding
                } else {
                    segments
                    switch section {
                    case "answers": answers
                    case "applied": applications
                    default: profile
                    }
                }
                if let b = jobs.busy { HStack { ProgressView().controlSize(.small); Text(b).font(.caption).foregroundStyle(Color.dim) } }
                if let e = jobs.error { Text(e).font(.caption).foregroundStyle(.red) }
                if let t = jobs.toast {
                    Text(t).font(.caption).foregroundStyle(Tab.jobs.tint)
                        .task(id: t) { try? await Task.sleep(for: .seconds(3)); jobs.toast = nil }
                }
            }
            .padding(14)
            .reportsFitHeight()
        }
        .confirmationDialog("Erase your job profile, saved answers, applications and stored resume?", isPresented: $confirmErase) {
            Button("Erase", role: .destructive) { jobs.eraseAll() }
        }
    }

    // MARK: First run

    private var onboarding: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { jobs.pickResume() } label: {
                VStack(spacing: 6) {
                    Image(systemName: "doc.text.magnifyingglass").font(.system(size: 26)).foregroundStyle(Tab.jobs.tint)
                    Text("Add your resume").font(.system(size: 13, weight: .semibold))
                    Text("PDF, Word or text. Click to choose.").font(.caption2).foregroundStyle(Color.dim)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 18)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).foregroundStyle(Tab.jobs.tint.opacity(0.6)))
            }
            .buttonStyle(.plain).disabled(jobs.busy != nil)
            Text("Orbit reads it once with your AI to build a profile, then fills job applications in your browser. Anything a form asks that it doesn't know, it asks you once and remembers. Everything is stored encrypted on this Mac.")
                .font(.caption).foregroundStyle(Color.dim)
        }
    }

    // MARK: Profile

    private var segments: some View {
        HStack(spacing: 4) {
            segment("profile", "Profile", "person.crop.circle", 0)
            segment("answers", "Answers", "text.bubble", jobs.data.answers.count)
            segment("applied", "Applied", "paperplane", jobs.data.applications.count)
        }
        .padding(4)
        .background(Capsule().fill(Color.white.opacity(0.07)))
    }

    private func segment(_ id: String, _ title: String, _ icon: String, _ count: Int) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { section = id } } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
                if count > 0 {
                    Text("\(count)").font(.system(size: 10, weight: .bold, design: .rounded))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.white.opacity(section == id ? 0.25 : 0.12)))
                }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 7)
            .background(Capsule().fill(section == id ? Tab.jobs.tint.opacity(0.32) : Color.clear))
            .foregroundStyle(section == id ? Color.white : Color.dim)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var initials: String {
        let p = jobs.data.profile
        return String((p.firstName.prefix(1) + p.lastName.prefix(1))).uppercased()
    }

    private var profile: some View {
        let p = jobs.data.profile
        let role = p.experience.first
        return VStack(alignment: .leading, spacing: 12) {
            // Identity
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Text(initials)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .frame(width: 48, height: 48)
                        .background(Circle().fill(LinearGradient(colors: [Tab.jobs.tint, Tab.files.tint],
                                                                 startPoint: .topLeading, endPoint: .bottomTrailing)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(p.firstName) \(p.lastName)").font(.system(size: 16, weight: .bold, design: .rounded))
                        if let role, !role.title.isEmpty {
                            Text([role.title, role.company].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.system(size: 11, weight: .medium)).foregroundStyle(Tab.jobs.tint).lineLimit(1)
                        }
                    }
                    Spacer()
                    Button { withAnimation(.easeOut(duration: 0.15)) { editBasics.toggle() } } label: {
                        Image(systemName: editBasics ? "checkmark" : "pencil").font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(editBasics ? Tab.jobs.tint.opacity(0.4) : Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain).help(editBasics ? "Done" : "Edit contact details")
                }
                if editBasics {
                    basics
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        contact("envelope", p.email)
                        contact("phone", p.phone)
                        contact("mappin.and.ellipse", [p.city, p.state].filter { !$0.isEmpty }.joined(separator: ", "))
                        contact("link", p.linkedin.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "www.", with: ""))
                    }
                }
                HStack(spacing: 8) {
                    stat(p.education.count, "Education", "graduationcap")
                    stat(p.experience.count, "Roles", "briefcase")
                    stat(p.projects.count, "Projects", "hammer")
                    stat(p.skills.count, "Skills", "sparkles")
                }
                HStack(spacing: 10) {
                    Image(systemName: "doc.text.fill").font(.system(size: 15)).foregroundStyle(Tab.jobs.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(jobs.data.resumeName).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Text("Attached to applications automatically").font(.system(size: 10)).foregroundStyle(Color.dim)
                    }
                    Spacer()
                    Button("Replace") { jobs.pickResume() }.buttonStyle(ChipButtonStyle()).disabled(jobs.busy != nil)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [Tab.jobs.tint.opacity(0.16), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Tab.jobs.tint.opacity(0.22)))
            )

            // Browser setup
            VStack(alignment: .leading, spacing: 10) {
                Label("Browser autofill", systemImage: "globe").font(.system(size: 12, weight: .semibold, design: .rounded))
                VStack(alignment: .leading, spacing: 8) {
                    step(1, "Open your browser's extensions page and turn on **Developer mode**.")
                    step(2, "Drag the **Orbit Browser Extension** folder onto that page.")
                    step(3, "On an application, click **Orbit autofill** at the bottom right.")
                }
                HStack(spacing: 6) {
                    Button { jobs.revealExtension() } label: { Label("Show folder", systemImage: "folder") }
                        .buttonStyle(ChipButtonStyle(tint: Tab.jobs.tint))
                    ForEach(jobs.installedBrowsers, id: \.bundle) { b in
                        Button { jobs.openExtensionsPage(bundle: b.bundle) } label: { Label(b.name, systemImage: "arrow.up.right") }
                            .buttonStyle(ChipButtonStyle())
                    }
                }
                Label("Orbit fills and highlights. It never clicks Submit.", systemImage: "checkmark.shield")
                    .font(.system(size: 10)).foregroundStyle(Color.dim)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07)))

            HStack {
                Spacer()
                Button { confirmErase = true } label: { Label("Erase job data", systemImage: "trash") }
                    .buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.red.opacity(0.75))
            }
        }
    }

    @ViewBuilder private func contact(_ icon: String, _ text: String) -> some View {
        if !text.isEmpty {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 10)).frame(width: 14).foregroundStyle(Color.dim)
                Text(text).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.85)).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func stat(_ n: Int, _ label: String, _ icon: String) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.system(size: 17, weight: .bold, design: .rounded))
            Label(label, systemImage: icon).labelStyle(.titleOnly).font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.dim)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
    }

    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(.system(size: 10, weight: .bold, design: .rounded))
                .frame(width: 18, height: 18)
                .background(Circle().fill(Tab.jobs.tint.opacity(0.3)))
            Text(text).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var basics: some View {
        VStack(spacing: 6) {
            HStack { field("First name", \.firstName); field("Last name", \.lastName) }
            HStack { field("Email", \.email); field("Phone", \.phone) }
            field("Street address", \.address)
            HStack { field("City", \.city); field("State", \.state); field("ZIP", \.zip) }
            field("Country", \.country)
            field("LinkedIn URL", \.linkedin)
            field("GitHub URL", \.github)
            field("Website", \.website)
        }
        .padding(.top, 4)
    }

    private func field(_ title: String, _ path: WritableKeyPath<ResumeProfile, String>) -> some View {
        TextField(title, text: Binding(get: { jobs.data.profile[keyPath: path] },
                                       set: { v in jobs.update { $0.profile[keyPath: path] = v } }))
            .textFieldStyle(OrbitFieldStyle()).font(.caption)
    }

    // MARK: Answers

    private var filteredAnswers: [SavedAnswer] {
        search.isEmpty ? jobs.data.answers : jobs.data.answers.filter {
            $0.question.localizedCaseInsensitiveContains(search) || $0.answer.localizedCaseInsensitiveContains(search)
        }
    }

    /// An icon and colour for what a saved question is about.
    private func look(for question: String) -> (String, Color) {
        switch FormMatcher.topic(question) {
        case "gender", "transgender", "pronouns", "orientation": return ("person.fill", Tab.jobs.tint)
        case "race", "hispanic": return ("globe.americas.fill", Tab.files.tint)
        case "veteran": return ("shield.lefthalf.filled", Tab.vault.tint)
        case "disability": return ("figure.roll", Tab.vault.tint)
        case "sponsorship": return ("airplane", Tab.reminders.tint)
        default: break
        }
        let q = question.lowercased()
        if q.contains("authoriz") || q.contains("eligible") || q.contains("legally") { return ("checkmark.seal.fill", Tab.vault.tint) }
        if q.contains("salary") || q.contains("compensation") || q.contains("pay") { return ("dollarsign.circle.fill", Tab.reminders.tint) }
        if q.contains("hear about") || q.contains("referr") { return ("megaphone.fill", Tab.files.tint) }
        if q.contains("start") || q.contains("available") || q.contains("notice") { return ("calendar", Tab.reminders.tint) }
        if q.contains("reloc") || q.contains("hybrid") || q.contains("office") || q.contains("remote") || q.contains("location") { return ("mappin.and.ellipse", Tab.files.tint) }
        return ("text.bubble.fill", Color(white: 0.75))
    }

    private var answers: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Add an answer", icon: "plus", tint: Tab.jobs.tint)
                TextField("Question, e.g. “Do you require sponsorship?”", text: $newQ).textFieldStyle(OrbitFieldStyle())
                HStack(spacing: 8) {
                    TextField("Your answer", text: $newA).textFieldStyle(OrbitFieldStyle())
                        .onSubmit { addAnswer() }
                    Button("Add") { addAnswer() }
                        .buttonStyle(ChipButtonStyle(tint: Tab.jobs.tint)).disabled(newQ.isEmpty || newA.isEmpty)
                }
                Text("Orbit reuses these when the same question comes up, in whatever wording the form uses.")
                    .font(.system(size: 10)).foregroundStyle(Color.dim)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [Tab.jobs.tint.opacity(0.16), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Tab.jobs.tint.opacity(0.22))))

            if jobs.data.answers.count > 6 {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Color.dim)
                    TextField("Search \(jobs.data.answers.count) answers", text: $search).textFieldStyle(.plain).font(.system(size: 12))
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Color.dim)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(Color.white.opacity(0.07)))
            }

            if jobs.data.answers.isEmpty {
                Text("No saved answers yet. They're added as you answer questions in the browser panel.")
                    .font(.caption).foregroundStyle(Color.dim).padding(.top, 4)
            }
            ForEach(filteredAnswers) { a in
                let style = look(for: a.question)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: style.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(style.1)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(style.1.opacity(0.16)))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(a.question.trimmingCharacters(in: CharacterSet(charactersIn: ": *")))
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.dim).lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        if editing == a.id {
                            HStack(spacing: 6) {
                                TextField("Answer", text: $editText).textFieldStyle(OrbitFieldStyle())
                                    .onSubmit { jobs.saveAnswer(question: a.question, answer: editText); editing = nil }
                                IconButton(icon: "checkmark", tint: Tab.vault.tint, help: "Save") {
                                    jobs.saveAnswer(question: a.question, answer: editText); editing = nil
                                }
                                IconButton(icon: "xmark", help: "Cancel") { editing = nil }
                            }
                        } else {
                            Text(a.answer).font(.system(size: 13, weight: .semibold, design: .rounded)).lineLimit(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 4)
                    if editing != a.id {
                        IconButton(icon: "pencil", help: "Edit") { editing = a.id; editText = a.answer }
                        IconButton(icon: "trash", tint: .red, help: "Delete") { jobs.deleteAnswer(a) }
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.06))))
            }
        }
    }

    private func addAnswer() {
        jobs.saveAnswer(question: newQ, answer: newA)
        newQ = ""; newA = ""
    }

    // MARK: Applications

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "Offer": return Tab.vault.tint
        case "Interview", "Online assessment": return Tab.reminders.tint
        case "Rejected": return Color.red.opacity(0.85)
        default: return Tab.jobs.tint
        }
    }

    private var applications: some View {
        VStack(alignment: .leading, spacing: 8) {
            if jobs.data.applications.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "paperplane").font(.system(size: 22)).foregroundStyle(Tab.jobs.tint)
                    Text("No applications yet").font(.system(size: 12, weight: .semibold))
                    Text("They're logged when you submit, or when you click Mark as applied in the browser panel.")
                        .font(.caption2).foregroundStyle(Color.dim).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 18)
            }
            ForEach(jobs.data.applications) { app in
                let tint = statusColor(app.status)
                HStack(spacing: 10) {
                    Text(String(app.company.prefix(1)).uppercased())
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.22)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.title.isEmpty ? app.url : app.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text("\(app.company.capitalized) · \(app.date.formatted(date: .abbreviated, time: .omitted))")
                            .font(.system(size: 10)).foregroundStyle(Color.dim)
                    }
                    Spacer(minLength: 4)
                    Menu {
                        ForEach(["Applied", "Online assessment", "Interview", "Offer", "Rejected"], id: \.self) { s in
                            Button(s) { jobs.setStatus(app, s) }
                        }
                        Divider()
                        Button("Remove", role: .destructive) { jobs.deleteApplication(app) }
                    } label: {
                        Text(app.status).font(.system(size: 10, weight: .bold, design: .rounded))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().fill(tint.opacity(0.25)))
                            .foregroundStyle(Color.white)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    if let u = URL(string: app.url) {
                        IconButton(icon: "arrow.up.right", help: "Open posting") { NSWorkspace.shared.open(u) }
                    }
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.06))))
            }
        }
    }
}

/// Small capsule button that matches the dark panel (system bordered buttons look grey and heavy here).
struct ChipButtonStyle: ButtonStyle {
    var tint: Color = .white
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Capsule().fill(tint.opacity(tint == .white ? (configuration.isPressed ? 0.2 : 0.11) : (configuration.isPressed ? 0.45 : 0.3))))
            .foregroundStyle(Color.white)
            .opacity(enabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}
