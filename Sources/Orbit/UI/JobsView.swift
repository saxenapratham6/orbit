import SwiftUI
import OrbitAI

struct JobsView: View {
    @EnvironmentObject var jobs: JobsModel
    // `-jobsSection applied` on the command line opens a section directly (used for screenshots).
    @State private var section = UserDefaults.standard.string(forKey: "jobsSection") ?? "profile"
    @State private var search = ""
    @State private var newQ = ""
    @State private var newA = ""
    @State private var editing: UUID?
    @State private var editText = ""
    @State private var editBasics = false
    @State private var confirmErase = false
    @State private var dropHover = false
    @State private var notesDraft: String?
    @State private var showAllCommon = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !jobs.data.hasProfile {
                    onboarding
                } else {
                    if let p = jobs.prompt { JobPromptCard(page: p) }
                    segments
                    switch section {
                    case "answers": answers
                    case "applied": applications
                    default: profile
                    }
                }
                if let b = jobs.busy { HStack { ProgressView().controlSize(.small); Text(b).font(.caption).foregroundStyle(Color.dim) } }
                if let e = jobs.error { Text(e).font(.caption).foregroundStyle(Theme.bad) }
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
        .background(Capsule().fill(Theme.card))
    }

    private func segment(_ id: String, _ title: String, _ icon: String, _ count: Int) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { section = id } } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
                if count > 0 {
                    Text("\(count)").font(.system(size: 10, weight: .bold, design: .rounded))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .foregroundStyle(section == id ? Theme.onAccent : Theme.ink).background(Capsule().fill(section == id ? Theme.lime : Theme.tone(0.10)))
                }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 7)
            .background(Capsule().fill(section == id ? Theme.control : Color.clear)
                .shadow(color: .black.opacity(section == id ? 0.08 : 0), radius: 2, y: 1))
            .foregroundStyle(section == id ? Theme.ink : Color.dim)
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
                        .foregroundStyle(Theme.onAccent)
                        .background(Circle().fill(Theme.lime))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(p.firstName) \(p.lastName)").font(.system(size: 16, weight: .bold, design: .rounded))
                        if let role, !role.title.isEmpty {
                            Text([role.title, role.company].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.lime).lineLimit(1)
                        }
                    }
                    Spacer()
                    Button { withAnimation(.easeOut(duration: 0.15)) { editBasics.toggle() } } label: {
                        Image(systemName: editBasics ? "checkmark" : "pencil").font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(editBasics ? Theme.lime.opacity(0.35) : Color.white.opacity(0.12)))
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
                    Image(systemName: "doc.text.fill").font(.system(size: 15)).foregroundStyle(Theme.lime)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(jobs.data.resumeName).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Text("Attached to applications automatically").font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.6))
                    }
                    Spacer()
                    Button("Replace") { jobs.pickResume() }.buttonStyle(ChipButtonStyle()).disabled(jobs.busy != nil)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
            }
            .padding(16)
            .foregroundStyle(Theme.ink)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.hero)
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.lime.opacity(0.22))))

            aboutYou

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
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))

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
                Image(systemName: icon).font(.system(size: 10)).frame(width: 14).foregroundStyle(Color.white.opacity(0.5))
                Text(text).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.88)).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func stat(_ n: Int, _ label: String, _ icon: String) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.system(size: 19, weight: .bold, design: .rounded))
            Label(label, systemImage: icon).labelStyle(.titleOnly).font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.09)))
    }

    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(.system(size: 10, weight: .bold, design: .rounded))
                .frame(width: 18, height: 18)
                .foregroundStyle(Theme.onAccent).background(Circle().fill(Theme.lime))
            Text(text).font(.system(size: 11)).foregroundStyle(Theme.tone(0.85)).fixedSize(horizontal: false, vertical: true)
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

    // MARK: About you and common questions

    private var aboutYou: some View {
        let saved = jobs.data.notes
        let text = notesDraft ?? saved
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "About you", icon: "text.quote", tint: Theme.lime)
            Text("Facts your resume doesn't say. Orbit treats these as true on every application.")
                .font(.system(size: 10)).foregroundStyle(Color.dim)
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("e.g. US citizen, no sponsorship needed. Open to relocating anywhere in the US. Graduating May 2027, available from June 2027. Targeting $130–150k base. Prefer hybrid. Heard about most roles on LinkedIn.")
                        .font(.system(size: 11)).foregroundStyle(Theme.tone(0.35))
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                TextEditor(text: Binding(get: { text }, set: { notesDraft = $0 }))
                    .font(.system(size: 11))
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 5).padding(.vertical, 4)
                    .frame(minHeight: 74, maxHeight: 140)
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.control))
            if let d = notesDraft, d != saved {
                HStack {
                    Spacer()
                    Button("Cancel") { notesDraft = nil }
                    Button("Save") { jobs.saveNotes(d); notesDraft = nil }.buttonStyle(ChipButtonStyle(tint: Tab.jobs.tint))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
    }

    /// Questions nearly every application asks. Answer once; Orbit maps them onto each form's wording.
    private static let common: [(q: String, options: [String])] = [
        ("Are you legally authorized to work in the United States?", ["Yes", "No"]),
        ("Will you now or in the future require visa sponsorship?", ["Yes", "No"]),
        ("Are you at least 18 years old?", ["Yes", "No"]),
        ("What are your salary expectations?", []),
        ("What is your earliest start date?", []),
        ("Are you willing to relocate?", ["Yes", "No", "Depends on location"]),
        ("How did you hear about this job?", ["LinkedIn", "Company website", "Referral", "Handshake", "Indeed", "Job fair"]),
        ("What is your notice period?", []),
        ("Do you have an active security clearance?", ["No", "Yes"]),
        ("Are you subject to a non-compete or non-solicitation agreement?", ["No", "Yes"]),
        ("What is your gender?", ["Male", "Female", "Non-binary", "Prefer not to say"]),
        ("Are you Hispanic or Latino?", ["No", "Yes", "Prefer not to say"]),
        ("What is your race?", ["Asian", "White", "Black or African American", "Hispanic or Latino",
                                "Native Hawaiian or Pacific Islander", "American Indian or Alaska Native", "Two or more races", "Prefer not to say"]),
        ("What is your veteran status?", ["I am not a veteran", "I am a veteran", "Prefer not to say"]),
        ("Do you have a disability?", ["No", "Yes", "Prefer not to say"]),
        ("What is your sexual orientation?", ["Heterosexual", "Gay or Lesbian", "Bisexual", "Prefer not to say"]),
        ("What are your pronouns?", ["He/Him", "She/Her", "They/Them", "Prefer not to say"]),
    ]

    private func commonAnswer(_ q: String) -> String? {
        FormMatcher.savedAnswer(label: q, saved: jobs.data.answers.map { (question: $0.question, answer: $0.answer) })
    }

    private var commonQuestions: some View {
        let missing = Self.common.filter { commonAnswer($0.q) == nil }
        let shown = showAllCommon ? Self.common : missing
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionHeader(title: "Common questions", icon: "checklist.checked", tint: Theme.lime)
                Spacer()
                Text(missing.isEmpty ? "All answered" : "\(Self.common.count - missing.count) of \(Self.common.count) answered")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(missing.isEmpty ? Theme.lime : Color.dim)
            }
            if shown.isEmpty {
                Text("Orbit can answer all the usual questions without asking you.").font(.system(size: 11)).foregroundStyle(Color.dim)
            }
            ForEach(shown, id: \.q) { item in
                CommonQuestionRow(question: item.q, options: item.options, current: commonAnswer(item.q)) { answer in
                    jobs.saveAnswer(question: item.q, answer: answer)
                }
            }
            Button(showAllCommon ? "Show only unanswered" : "Review all \(Self.common.count)") { showAllCommon.toggle() }
                .buttonStyle(.plain).font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.dim)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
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
        return ("text.bubble.fill", Theme.neutral)
    }

    private var answers: some View {
        VStack(alignment: .leading, spacing: 10) {
            commonQuestions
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
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))

            if jobs.data.answers.count > 6 {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Color.dim)
                    TextField("Search \(jobs.data.answers.count) answers", text: $search).textFieldStyle(.plain).font(.system(size: 12))
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Color.dim)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(Theme.card))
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
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.control))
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
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            }
            if !jobs.data.essays.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: "Your past written answers", icon: "doc.text", tint: Tab.jobs.tint)
                    Text("Orbit learns your voice and real details from these. It adapts them; it never pastes them.")
                        .font(.system(size: 10)).foregroundStyle(Color.dim)
                    ForEach(jobs.data.essays.prefix(12)) { e in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(e.question).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.dim).lineLimit(2)
                                Text(e.answer).font(.system(size: 11)).lineLimit(3)
                            }
                            Spacer(minLength: 4)
                            IconButton(icon: "trash", tint: Theme.bad, help: "Forget") { jobs.deleteEssay(e) }
                        }
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                    }
                }
                .padding(.top, 6)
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

    /// Across every page Orbit filled: how much it got, what it left for you, what it learned.
    @ViewBuilder private var autofillSummary: some View {
        let fills = jobs.data.fills
        if !fills.isEmpty {
            let total = fills.reduce(0) { $0 + $1.total }, filled = fills.reduce(0) { $0 + $1.filled }
            let asked = fills.reduce(0) { $0 + $1.asked }, learned = fills.reduce(0) { $0 + $1.learned }
            let pct = total > 0 ? Int((Double(filled) / Double(total) * 100).rounded()) : 0
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(pct)%").font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(Theme.lime)
                    Text("of fields filled by Orbit").font(.system(size: 11)).foregroundStyle(Color.dim)
                    Spacer()
                    Text("\(fills.count) page\(fills.count == 1 ? "" : "s")").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.dim)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.control)
                        Capsule().fill(Theme.lime).frame(width: max(6, g.size.width * CGFloat(pct) / 100))
                    }
                }
                .frame(height: 6)
                HStack(spacing: 14) {
                    stat("\(filled)", "filled"); stat("\(asked)", "left for you"); stat("\(learned)", "learned from you")
                }
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.bubble").foregroundStyle(Color.dim)
                    Text(jobs.reports.isEmpty ? "Missed something? Use Report a miss in the browser panel."
                                              : "\(jobs.reports.count) miss report\(jobs.reports.count == 1 ? "" : "s") saved")
                        .font(.system(size: 10)).foregroundStyle(Color.dim)
                    Spacer()
                    if !jobs.reports.isEmpty {
                        Button("Show") { jobs.revealReports() }.buttonStyle(ChipButtonStyle())
                        Button { jobs.deleteReports() } label: { Image(systemName: "trash") }.buttonStyle(ChipButtonStyle()).help("Delete miss reports")
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        }
    }

    private func stat(_ n: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(n).font(.system(size: 13, weight: .bold, design: .rounded))
            Text(label).font(.system(size: 9)).foregroundStyle(Color.dim)
        }
    }

    private var applications: some View {
        VStack(alignment: .leading, spacing: 8) {
            autofillSummary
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
                        .foregroundStyle(Theme.ink).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.control))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.title.isEmpty ? app.url : app.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 4) {
                            Text("\(app.company.capitalized) · \(app.date.formatted(date: .abbreviated, time: .omitted))")
                            if let f = jobs.fillStat(for: app), f.total > 0 {
                                Text("· Orbit \(f.filled)/\(f.total)").foregroundStyle(f.asked == 0 ? Theme.lime : Color.dim)
                                    .help("\(f.filled) of \(f.total) fields filled, \(f.asked) left for you, \(f.learned) learned from you")
                            }
                        }
                        .font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1)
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
                            .background(Capsule().fill(app.status == "Applied" ? Theme.control : tint.opacity(0.18)))
                            .foregroundStyle(app.status == "Applied" ? Theme.ink : tint)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    if let u = URL(string: app.url) {
                        IconButton(icon: "arrow.up.right", help: "Open posting") { NSWorkspace.shared.open(u) }
                    }
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            }
            QuietSitesRow()
        }
    }
}

/// Capsule button. Plain = soft grey pill; with a tint = the lime primary pill.
struct ChipButtonStyle: ButtonStyle {
    var tint: Color? = nil
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let primary = tint != nil
        configuration.label
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(primary ? Theme.lime : Theme.control))
            .foregroundStyle(primary ? Theme.onAccent : Theme.ink)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

/// One standard question: tap an option (or type) to save it. Shows the current answer when there is one.
struct CommonQuestionRow: View {
    let question: String
    let options: [String]
    let current: String?
    let onSave: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(question).font(.system(size: 11, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let current { Text(current).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.lime).lineLimit(1) }
            }
            if options.isEmpty {
                HStack(spacing: 6) {
                    TextField(current ?? "Your answer", text: $text).textFieldStyle(OrbitFieldStyle()).onSubmit(save)
                    Button("Save", action: save).buttonStyle(ChipButtonStyle(tint: Tab.jobs.tint)).disabled(text.isEmpty)
                }
            } else {
                FlowRow(spacing: 5) {
                    ForEach(options, id: \.self) { o in
                        let on = current.map { FormMatcher.bestOption($0, options: [o]) == o || $0 == o } ?? false
                        Button(o) { onSave(o) }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Capsule().fill(on ? Theme.lime : Theme.control))
                            .foregroundStyle(on ? Theme.onAccent : Theme.ink)
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        onSave(t); text = ""
    }
}

/// Lays children out left to right, wrapping onto new lines.
struct FlowRow: SwiftUI.Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + spacing; line = 0 }
            x += s.width + spacing; line = max(line, s.height)
        }
        return CGSize(width: width, height: y + line)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; line = max(line, s.height)
        }
    }
}
