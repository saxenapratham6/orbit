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

    /// Different wordings forms use for the same answer. Each inner list is one meaning.
    private static let synonyms: [[String]] = [
        ["united states", "united states of america", "usa", "us", "u s", "u s a", "america"],
        ["united kingdom", "uk", "great britain", "u k"],
        ["yes", "y", "true"], ["no", "n", "false"],
        ["male", "man", "cisgender man", "cisgender male", "cis man", "cis male", "m"],
        ["female", "woman", "cisgender woman", "cisgender female", "cis woman", "cis female", "f"],
        ["non binary", "nonbinary", "non binary third gender", "genderqueer", "gender non conforming", "gender nonconforming"],
        ["he him", "he him his", "he"], ["she her", "she her hers", "she"], ["they them", "they them theirs", "they"],
        ["heterosexual", "straight", "straight heterosexual", "heterosexual straight"],
        ["gay", "gay or lesbian", "homosexual", "lesbian", "gay lesbian"],
        ["bisexual", "bisexual pansexual", "bi"],
        ["asian", "asian not hispanic or latino", "asian american", "east asian", "south asian", "southeast asian"],
        ["white", "white not hispanic or latino", "caucasian", "white caucasian"],
        ["black", "black or african american", "african american", "black or african american not hispanic or latino", "black african american"],
        ["hispanic", "hispanic or latino", "latino", "latinx", "hispanic or latinx", "hispanic latino", "latina", "latine", "hispanic latinx"],
        ["two or more races", "two or more races not hispanic or latino", "multiracial", "mixed", "two or more"],
        ["native american", "american indian or alaska native", "american indian or alaskan native", "american indian", "indigenous"],
        ["pacific islander", "native hawaiian or other pacific islander", "native hawaiian or pacific islander", "native hawaiian"],
        ["i am not a veteran", "i am not a protected veteran", "not a veteran", "not a protected veteran", "non veteran",
         "i am not a u s military protected veteran", "no i am not a veteran", "i am not a protected veteran or military spouse"],
        ["i am a veteran", "i identify as one or more of the classifications of a protected veteran", "protected veteran",
         "veteran", "i am a protected veteran", "yes i am a veteran"],
        ["no i do not have a disability", "no i do not have a disability and have not had one in the past", "i do not have a disability",
         "no i don t have a disability", "no i don t have a disability or a history record of having a disability", "no disability"],
        ["yes i have a disability", "yes i have a disability or have had one in the past", "i have a disability",
         "yes i have a disability or have a history record of having a disability"],
        ["bachelor s", "bachelors", "bachelor", "bachelor of science", "bachelor of arts", "bs", "ba", "b s", "b a", "bsc", "undergraduate",
         "bachelor s degree", "bachelors degree"],
        ["master s", "masters", "master", "master of science", "ms", "m s", "msc", "master s degree", "masters degree"],
        ["decline to self identify", "prefer not to say", "i don t wish to answer", "decline to answer", "prefer not to disclose",
         "i do not wish to answer", "choose not to disclose", "decline to state", "i prefer not to answer", "prefer not to answer",
         "i do not want to answer", "i don t want to answer", "decline", "i decline to self identify", "do not wish to disclose",
         "i choose not to disclose", "not specified", "i prefer not to say", "i do not wish to disclose"],
    ]

    /// Yes/no answers in the many forms they take ("No, I do not require sponsorship").
    private static func polarity(_ n: String) -> Bool? {
        if n == "yes" || n.hasPrefix("yes ") || n == "y" || n == "true" { return true }
        if n == "no" || n.hasPrefix("no ") || n == "n" || n == "false" { return false }
        return nil
    }

    /// The option that means `value`, or nil if none clearly does.
    public static func bestOption(_ value: String, options: [String]) -> String? {
        let v = normalize(value)
        guard !v.isEmpty else { return nil }
        let normed = options.map(normalize)
        if let i = normed.firstIndex(of: v) { return options[i] }
        if let group = synonyms.first(where: { $0.contains(v) }), let i = normed.firstIndex(where: { group.contains($0) }) {
            return options[i]
        }
        // "No" -> "No, I do not require sponsorship" (only when exactly one option is a yes/no of that kind).
        if let want = polarity(v), v.split(separator: " ").count <= 2 {
            let hits = normed.enumerated().filter { polarity($0.element) == want }
            if hits.count == 1 { return options[hits[0].offset] }
        }
        // "Bachelor of Science in Computer Science" -> "Bachelor's Degree"
        if polarity(v) == nil, let group = synonyms.first(where: { g in g.contains { v.hasPrefix($0 + " ") || v == $0 } }) {
            // Several options starting the same way are different answers; picking one would be a guess.
            let hits = normed.enumerated().filter { o in group.contains { o.element.hasPrefix($0 + " ") || o.element == $0 } }
            if hits.count == 1 { return options[hits[0].offset] }
        }
        if polarity(v) != nil, v.split(separator: " ").count <= 2 { return nil }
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

    /// What a personal question is about, however it's worded ("Gender", "I identify my gender as:").
    /// Only topics whose answer doesn't depend on the job or the country.
    public static func topic(_ label: String) -> String? {
        let n = normalize(label)
        guard !n.isEmpty, n.split(separator: " ").count <= 30 else { return nil }
        let has = { (p: String) in n.range(of: p, options: .regularExpression) != nil }
        if has("sexual orientation|\\borientation\\b") { return "orientation" }
        if has("transgender") { return "transgender" }
        if has("pronoun") { return "pronouns" }
        if has("\\bgender\\b|\\bsex\\b") { return "gender" }
        if has("hispanic|latino|latinx") && !has("race|ethnic") { return "hispanic" }
        if has("\\brace\\b|ethnic") { return "race" }
        if has("veteran|military service|armed forces") { return "veteran" }
        if has("disabilit") { return "disability" }
        if has("sponsor") && has("visa|immigration|work authorization|employment|require|need") { return "sponsorship" }
        // Work authorization depends on the country, so only the US wording is treated as one topic.
        if has("authoriz|eligible to work|legally (work|able|permitted)|right to work|legal right") && has("united states|\\bu s\\b|\\busa?\\b") { return "us-authorization" }
        if has("at least 18|18 years|over 18|18 or older|legal age") { return "adult" }
        if has("how did you (hear|find|learn)|where did you (hear|find|learn)|source of (referral|application)") { return "source" }
        if has("relocat") { return "relocation" }
        if has("notice period|how much notice") { return "notice" }
        if has("(salary|compensation|pay|base) (expectation|requirement|range)|(expected|desired) (salary|compensation|pay|base)|salary expectations") { return "salary" }
        if has("security clearance") { return "clearance" }
        if has("non compete|noncompete|non solicit|restrictive covenant") { return "noncompete" }
        if has("(earliest|available|when can you) (to )?start|start date|availability to start") { return "start" }
        return nil
    }

    /// The answer you gave before to the same question: identical wording, nearly identical
    /// wording, or a differently-worded question about the same personal topic.
    public static func savedAnswer(label: String, saved: [(question: String, answer: String)]) -> String? {
        let n = normalize(label)
        guard !n.isEmpty else { return nil }
        if let exact = saved.first(where: { normalize($0.question) == n }) { return exact.answer }
        let best = saved.map { ($0.answer, similarity($0.question, label)) }.max { $0.1 < $1.1 }
        if let b = best, b.1 >= 0.8 { return b.0 }
        if let t = topic(label), let hit = saved.first(where: { topic($0.question) == t }) { return hit.answer }
        return nil
    }

    /// Maps a "pick several" answer ("Asian | White") onto the form's options. Nil if none match.
    public static func bestOptions(_ value: String, options: [String]) -> String? {
        let parts = value.split(whereSeparator: { $0 == "|" || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var picked: [String] = []
        for p in parts { if let o = bestOption(p, options: options), !picked.contains(o) { picked.append(o) } }
        return picked.isEmpty ? nil : picked.joined(separator: " | ")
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
