import XCTest
@testable import OrbitAI

final class FormMatcherTests: XCTestCase {
    var profile: ResumeProfile {
        var p = ResumeProfile()
        p.firstName = "Ada"; p.lastName = "Lovelace"; p.email = "ada@example.com"; p.phone = "555-010-2030"
        p.city = "Boston"; p.state = "Massachusetts"; p.country = "United States"; p.zip = "02115"
        p.linkedin = "https://linkedin.com/in/ada"; p.github = "https://github.com/ada"
        var e = Education(); e.school = "Northeastern University"; e.degree = "Bachelor of Science"; e.field = "Computer Science"
        e.gpa = "3.8"; e.endDate = "2027-05"
        p.education = [e]
        var x = Experience(); x.company = "Analytical Engines"; x.title = "Software Engineer Intern"
        p.experience = [x]
        return p
    }

    func testProfileLabels() {
        let cases: [(String, String)] = [
            ("First Name *", "Ada"), ("Last name", "Lovelace"), ("Full name", "Ada Lovelace"), ("Name", "Ada Lovelace"),
            ("Email Address", "ada@example.com"), ("Phone number (required)", "555-010-2030"),
            ("LinkedIn Profile URL", "https://linkedin.com/in/ada"), ("GitHub", "https://github.com/ada"),
            ("Website", "https://github.com/ada"), ("City", "Boston"), ("State / Province", "Massachusetts"),
            ("Zip code", "02115"), ("Country", "United States"), ("Location", "Boston, Massachusetts"),
            ("School", "Northeastern University"), ("Degree", "Bachelor of Science"), ("Major", "Computer Science"),
            ("GPA", "3.8"), ("Expected graduation date", "2027-05"), ("Current company", "Analytical Engines"),
            ("Current job title", "Software Engineer Intern"),
        ]
        for (label, want) in cases {
            XCTAssertEqual(FormMatcher.profileValue(label: label, profile: profile), want, label)
        }
    }

    func testQuestionsAreNotProfileFields() {
        for q in ["Why do you want to work at our company and what excites you about this role?",
                  "Are you legally authorized to work in the United States?",
                  "Will you now or in the future require sponsorship?", "Company name of your reference's employer please"] {
            XCTAssertNil(FormMatcher.profileValue(label: q, profile: profile), q)
        }
        XCTAssertNil(FormMatcher.profileValue(label: "Middle name", profile: profile))
    }

    func testOptions() {
        XCTAssertEqual(FormMatcher.bestOption("United States", options: ["Canada", "United States of America", "Mexico"]), "United States of America")
        XCTAssertEqual(FormMatcher.bestOption("Yes", options: ["No", "Yes"]), "Yes")
        XCTAssertEqual(FormMatcher.bestOption("no", options: ["Yes, I do", "No, I do not"]), "No, I do not")
        XCTAssertNil(FormMatcher.bestOption("no", options: ["Nothing yet", "Not sure"]))
        XCTAssertEqual(FormMatcher.bestOption("Massachusetts", options: ["Maine", "Massachusetts (MA)", "Michigan"]), "Massachusetts (MA)")
        XCTAssertEqual(FormMatcher.bestOption("Bachelor of Science", options: ["High School", "Bachelor's Degree", "Master's Degree"]), "Bachelor's Degree")
        XCTAssertEqual(FormMatcher.bestOption("Prefer not to say", options: ["Male", "Female", "Decline to self-identify"]), "Decline to self-identify")
        XCTAssertNil(FormMatcher.bestOption("Purple", options: ["Red", "Green"]))
    }

    func testSavedAnswers() {
        let saved = [(question: "Are you legally authorized to work in the United States?", answer: "Yes"),
                     (question: "Will you now or in the future require visa sponsorship?", answer: "No"),
                     (question: "How did you hear about us?", answer: "LinkedIn")]
        XCTAssertEqual(FormMatcher.savedAnswer(label: "Are you legally authorized to work in the United States? *", saved: saved), "Yes")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "Will you now, or in the future, require visa sponsorship?", saved: saved), "No")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "How did you hear about this job?", saved: saved), "LinkedIn")
        XCTAssertNil(FormMatcher.savedAnswer(label: "Are you authorized to work in Canada?", saved: saved))
        // Opposite-meaning questions must not cross-match.
        XCTAssertNil(FormMatcher.savedAnswer(label: "Do you have a non-compete agreement?", saved: saved))
    }

    func testWorthSaving() {
        XCTAssertTrue(FormMatcher.worthSaving(label: "Expected salary", answer: "90000", type: "text"))
        XCTAssertFalse(FormMatcher.worthSaving(label: "Password", answer: "x", type: "password"))
        XCTAssertFalse(FormMatcher.worthSaving(label: "Social Security Number", answer: "123", type: "text"))
        XCTAssertFalse(FormMatcher.worthSaving(label: "Salary", answer: "  ", type: "text"))
    }
}
