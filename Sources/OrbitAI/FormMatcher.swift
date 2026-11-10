import Foundation

/// Pure rules that answer form fields without any AI: profile lookups, option matching,
/// and matching a question against answers you've saved before.
public enum FormMatcher {
    public static func normalize(_ s: String) -> String {
        var t = s.lowercased()
        for junk in ["(required)", "(optional)", "required", "optional", "*"] { t = t.replacingOccurrences(of: junk, with: " ") }
        t = String(t.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        return t.split(separator: " ").joined(separator: " ")
    }

    private static let stop: Set<String> = ["a", "an", "the", "of", "to", "for", "in", "on", "at", "is", "are", "do", "does", "you",
                                            "your", "please", "enter", "select", "provide", "what", "s", "we", "our", "this", "that",
                                            "will", "would", "or", "and", "if", "be", "have", "with", "us", "now", "any", "i", "my", "me"]

    private static func tokens(_ s: String) -> Set<String> {
        Set(normalize(s).split(separator: " ").map(String.init).filter { !stop.contains($0) })
    }

    /// Jaccard similarity over meaningful words, 0...1.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let x = tokens(a), y = tokens(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return Double(x.intersection(y).count) / Double(x.union(y).count)
    }

    // MARK: Profile

    private static let rules: [(pattern: String, value: (ResumeProfile) -> String)] = [
        (#"\b(first|given) name\b|^first$|preferred name"#, { $0.firstName }),
        (#"\b(last|family) name\b|surname|^last$"#, { $0.lastName }),
        (#"^(full |legal |your )?name$|^full legal name$"#, { [$0.firstName, $0.lastName].filter { !$0.isEmpty }.joined(separator: " ") }),
        (#"e ?mail"#, { $0.email }),
        (#"phone|mobile|telephone|cell"#, { $0.phone }),
        (#"linkedin"#, { $0.linkedin }),
        (#"github"#, { $0.github }),
        (#"portfolio|website|personal (site|url)|^url$"#, { $0.website.isEmpty ? $0.github : $0.website }),
        (#"address( line)? ?1?$|street"#, { $0.address }),
        (#"\bcity\b|\btown\b"#, { $0.city }),
        (#"\bstate\b|province|region"#, { $0.state }),
        (#"\bzip\b|postal"#, { $0.zip }),
        (#"country"#, { $0.country }),
        (#"^(current )?location$|where are you (based|located)|city and state"#, { [$0.city, $0.state].filter { !$0.isEmpty }.joined(separator: ", ") }),
        (#"school|university|college|institution"#, { $0.education.first?.school ?? "" }),
        (#"\bdegree\b"#, { $0.education.first?.degree ?? "" }),
        (#"\bmajor\b|field of study|discipline|area of study"#, { $0.education.first?.field ?? "" }),
        (#"\bgpa\b|grade point"#, { $0.education.first?.gpa ?? "" }),
        (#"graduation|grad (date|year)"#, { $0.education.first?.endDate ?? "" }),
        (#"(current|most recent|latest) (company|employer)|^(company|employer)( name)?$"#, { $0.experience.first?.company ?? "" }),
        (#"(current|most recent|latest) (job )?(title|role|position)|^(job )?title$"#, { $0.experience.first?.title ?? "" }),
    ]

    /// The profile's answer for a short, factual label ("First name", "LinkedIn URL"). Nil for real questions.
    public static func profileValue(label: String, profile: ResumeProfile) -> String? {
        let n = normalize(label)
        // Long labels are questions ("Why do you want to work at our company?"), not profile fields.
        guard !n.isEmpty, n.split(separator: " ").count <= 6 else { return nil }
        for rule in rules where n.range(of: rule.pattern, options: .regularExpression) != nil {
            let v = rule.value(profile).trimmingCharacters(in: .whitespaces)
            return v.isEmpty ? nil : v
        }
        return nil
    }

    // MARK: Options

    private static let synonyms: [[String]] = [
        ["united states", "united states of america", "usa", "us", "u s", "u s a", "america"],
        ["united kingdom", "uk", "great britain", "u k"],
        ["yes", "y", "true"], ["no", "n", "false"],
        ["male", "man"], ["female", "woman"],
        ["bachelor s", "bachelors", "bachelor", "bachelor of science", "bachelor of arts", "bs", "ba", "b s", "b a", "bsc", "undergraduate"],
        ["master s", "masters", "master", "master of science", "ms", "m s", "msc"],
        ["decline to self identify", "prefer not to say", "i don t wish to answer", "decline to answer", "prefer not to disclose",
         "i do not wish to answer", "choose not to disclose", "decline to state"],
    ]

    /// The option that means `value`, or nil if none clearly does.
    public static func bestOption(_ value: String, options: [String]) -> String? {
        let v = normalize(value)
        guard !v.isEmpty else { return nil }
        let normed = options.map(normalize)
        if let i = normed.firstIndex(of: v) { return options[i] }
        if let group = synonyms.first(where: { $0.contains(v) }), let i = normed.firstIndex(where: { group.contains($0) }) {
            return options[i]
        }
        // "Bachelor of Science in Computer Science" -> "Bachelor's Degree"
        if let group = synonyms.first(where: { g in g.contains { v.hasPrefix($0 + " ") || v == $0 } }),
           let i = normed.firstIndex(where: { o in group.contains { o.hasPrefix($0 + " ") || o == $0 } }) {
            return options[i]
        }
        // Whole-phrase containment either way, longest option first ("California" in "California (CA)").
        let byLength = normed.enumerated().filter { !$0.element.isEmpty }.sorted { $0.element.count > $1.element.count }
        if let hit = byLength.first(where: { (" " + $0.element + " ").contains(" " + v + " ") || (" " + v + " ").contains(" " + $0.element + " ") }) {
            // Don't let "no" match inside a longer unrelated option.
            if min(hit.element.count, v.count) >= 3 { return options[hit.offset] }
        }
        let scored = options.map { ($0, similarity($0, value)) }.max { $0.1 < $1.1 }
        if let s = scored, s.1 >= 0.6 { return s.0 }
        return nil
    }

    // MARK: Saved answers

    /// The answer you gave before to the same (or nearly the same) question.
    public static func savedAnswer(label: String, saved: [(question: String, answer: String)]) -> String? {
        let n = normalize(label)
        guard !n.isEmpty else { return nil }
        if let exact = saved.first(where: { normalize($0.question) == n }) { return exact.answer }
        let best = saved.map { ($0.answer, similarity($0.question, label)) }.max { $0.1 < $1.1 }
        if let b = best, b.1 >= 0.8 { return b.0 }
        return nil
    }

    /// Answers worth remembering: real questions, not profile basics or one-off noise.
    public static func worthSaving(label: String, answer: String, type: String) -> Bool {
        let n = normalize(label)
        guard n.count >= 3, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if ["password", "file", "hidden", "search"].contains(type) { return false }
        if n.range(of: #"password|captcha|verification code|ssn|social security|credit card|card number|cvv|routing|account number"#,
                   options: .regularExpression) != nil { return false }
        return true
    }
}
