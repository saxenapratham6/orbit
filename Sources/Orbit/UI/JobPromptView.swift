import SwiftUI

extension JobPage {
    /// "Chime" from the page's reported company, else the site.
    var displayCompany: String {
        let c = company.trimmingCharacters(in: .whitespaces)
        if !c.isEmpty, !["greenhouse", "lever", "ashbyhq", "myworkdayjobs", "boards", "jobs"].contains(c.lowercased()) { return c.capitalized }
        return host.replacingOccurrences(of: "www.", with: "")
    }
    var displayTitle: String {
        // Page titles often read "Job Application for Software Engineer at Chime".
        var t = title
        for junk in ["Job Application for ", "Application for ", "Apply for ", "Apply - ", " - Greenhouse", " | Lever", " @ Ashby"] {
            t = t.replacingOccurrences(of: junk, with: "")
        }
        return t.trimmingCharacters(in: .whitespaces)
    }
}

/// Slides out beside the bubble when an application is open in your browser.
struct BubbleJobCallout: View {
    @EnvironmentObject var jobs: JobsModel
    let page: JobPage

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "briefcase.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.lime)
            VStack(alignment: .leading, spacing: 0) {
                Text(page.displayCompany).font(.system(size: 12, weight: .semibold, design: .rounded)).lineLimit(1)
                Text(page.displayTitle.isEmpty ? "Application open" : page.displayTitle)
                    .font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1)
            }
            .frame(maxWidth: 130, alignment: .leading)
            Button("Autofill") { jobs.autofillPage() }.buttonStyle(ChipButtonStyle(tint: Theme.lime))
                .help("Fill this application in your browser")
            Button { jobs.dismissPage() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(Color.dim).help("Not now")
        }
        .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 7)
        .background(
            Capsule().fill(Theme.bg)
                .overlay(Capsule().strokeBorder(Theme.lime.opacity(0.45)))
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
        )
        .contextMenu {
            Button("Autofill This Application") { jobs.autofillPage() }
            Button("Not Now") { jobs.dismissPage() }
            Button("Don't Ask on \(page.host)") { jobs.silenceSite() }
        }
        .transition(.scale(scale: 0.4, anchor: .trailing).combined(with: .opacity))
    }
}

/// Top of the Jobs tab while an application is open.
struct JobPromptCard: View {
    @EnvironmentObject var jobs: JobsModel
    let page: JobPage

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "briefcase.fill").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.onAccent).frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.lime))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Application open in your browser").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.lime)
                    Text(page.displayTitle.isEmpty ? page.displayCompany : "\(page.displayTitle) · \(page.displayCompany)")
                        .font(.system(size: 12, weight: .semibold, design: .rounded)).lineLimit(2)
                }
            }
            HStack(spacing: 6) {
                Button { jobs.autofillPage() } label: { Label("Autofill it", systemImage: "wand.and.stars") }
                    .buttonStyle(ChipButtonStyle(tint: Theme.lime))
                Button("Not now") { jobs.dismissPage() }.buttonStyle(ChipButtonStyle())
                Spacer()
                Button("Don't ask on this site") { jobs.silenceSite() }
                    .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(Color.dim)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.lime.opacity(0.10))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.lime.opacity(0.35))))
    }
}

/// Sites you asked Orbit not to offer autofill on, with a way back.
struct QuietSitesRow: View {
    @EnvironmentObject var jobs: JobsModel
    var body: some View {
        if !jobs.quietSites.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Not offering autofill on").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.dim)
                FlowRow(spacing: 6) {
                    ForEach(jobs.quietSites, id: \.self) { h in
                        Button { jobs.unsilence(h) } label: { Label(h, systemImage: "xmark") }
                            .buttonStyle(ChipButtonStyle()).help("Offer autofill on \(h) again")
                    }
                }
            }
            .padding(.top, 6)
        }
    }
}
