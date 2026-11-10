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
                    Picker("", selection: $section) {
                        Text("Profile").tag("profile")
                        Text("Answers (\(jobs.data.answers.count))").tag("answers")
                        Text("Applied (\(jobs.data.applications.count))").tag("applied")
                    }.pickerStyle(.segmented).labelsHidden()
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

    private var profile: some View {
        let p = jobs.data.profile
        return VStack(alignment: .leading, spacing: 12) {
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(p.firstName) \(p.lastName)").font(.system(size: 14, weight: .bold))
                            Text([p.email, p.phone].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(Color.dim).lineLimit(1)
                        }
                        Spacer()
                        Button(editBasics ? "Done" : "Edit") { editBasics.toggle() }.font(.caption)
                    }
                    Text("\(p.education.count) education · \(p.experience.count) roles · \(p.projects.count) projects · \(p.skills.count) skills")
                        .font(.caption2).foregroundStyle(Color.dim)
                    HStack {
                        Image(systemName: "doc.fill").foregroundStyle(Tab.jobs.tint)
                        Text(jobs.data.resumeName).font(.caption).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Replace resume") { jobs.pickResume() }.font(.caption).disabled(jobs.busy != nil)
                    }
                    if editBasics { basics }
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Browser autofill").font(.caption.weight(.semibold)).foregroundStyle(Color.dim)
                    Text("1. Open your browser's extensions page and turn on Developer mode.\n2. Drag the “Orbit Browser Extension” folder onto that page.\n3. On a job application, click “Orbit autofill” (bottom right) or the Orbit toolbar button.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Show extension folder") { jobs.revealExtension() }
                        ForEach(jobs.installedBrowsers, id: \.bundle) { b in
                            Button("\(b.name) extensions") { jobs.openExtensionsPage(bundle: b.bundle) }
                        }
                    }.font(.caption)
                    Text("Orbit fills and highlights; it never clicks Submit. Works in Chrome, Brave, Edge and Arc.")
                        .font(.caption2).foregroundStyle(Color.dim)
                }
            }
            Button("Erase job data…", role: .destructive) { confirmErase = true }.font(.caption)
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
            .textFieldStyle(.roundedBorder).font(.caption)
    }

    // MARK: Answers

    private var filteredAnswers: [SavedAnswer] {
        search.isEmpty ? jobs.data.answers : jobs.data.answers.filter {
            $0.question.localizedCaseInsensitiveContains(search) || $0.answer.localizedCaseInsensitiveContains(search)
        }
    }

    private var answers: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Answers you've given on applications. Orbit reuses them when the same question comes up, and the AI uses them as facts about you.")
                .font(.caption2).foregroundStyle(Color.dim)
            Card {
                VStack(spacing: 6) {
                    TextField("Question, e.g. “Do you require sponsorship?”", text: $newQ).textFieldStyle(.roundedBorder)
                    HStack {
                        TextField("Your answer", text: $newA).textFieldStyle(.roundedBorder)
                        Button("Add") { jobs.saveAnswer(question: newQ, answer: newA); newQ = ""; newA = "" }
                            .disabled(newQ.isEmpty || newA.isEmpty)
                    }
                }.font(.caption)
            }
            if jobs.data.answers.count > 6 { TextField("Search answers", text: $search).textFieldStyle(.roundedBorder).font(.caption) }
            ForEach(filteredAnswers) { a in
                VStack(alignment: .leading, spacing: 4) {
                    Text(a.question).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.dim).lineLimit(3)
                    if editing == a.id {
                        HStack {
                            TextField("Answer", text: $editText).textFieldStyle(.roundedBorder).font(.caption)
                                .onSubmit { jobs.saveAnswer(question: a.question, answer: editText); editing = nil }
                            Button("Save") { jobs.saveAnswer(question: a.question, answer: editText); editing = nil }.font(.caption)
                        }
                    } else {
                        HStack(alignment: .top) {
                            Text(a.answer).font(.system(size: 12)).lineLimit(4)
                            Spacer()
                            Button { editing = a.id; editText = a.answer } label: { Image(systemName: "pencil") }.buttonStyle(.plain)
                            Button { jobs.deleteAnswer(a) } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(Color.dim)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.09)))
            }
        }
    }

    // MARK: Applications

    private var applications: some View {
        VStack(alignment: .leading, spacing: 6) {
            if jobs.data.applications.isEmpty {
                Text("Applications you submit (or mark as applied in the browser panel) are logged here.")
                    .font(.caption).foregroundStyle(Color.dim)
            }
            ForEach(jobs.data.applications) { app in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.title.isEmpty ? app.url : app.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Text("\(app.company) · \(app.date.formatted(date: .abbreviated, time: .omitted))").font(.caption2).foregroundStyle(Color.dim)
                    }
                    Spacer()
                    Menu(app.status) {
                        ForEach(["Applied", "Online assessment", "Interview", "Offer", "Rejected"], id: \.self) { s in
                            Button(s) { jobs.setStatus(app, s) }
                        }
                        Divider()
                        Button("Remove", role: .destructive) { jobs.deleteApplication(app) }
                    }
                    .menuStyle(.borderlessButton).fixedSize().font(.caption)
                    if let u = URL(string: app.url) {
                        Button { NSWorkspace.shared.open(u) } label: { Image(systemName: "arrow.up.right.square") }.buttonStyle(.plain)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.09)))
            }
        }
    }
}
