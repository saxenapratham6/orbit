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

    func testAnswersAdaptToEachFormsWording() {
        let cases: [(String, [String], String)] = [
            ("Male", ["Man", "Woman", "Non-binary", "I don't wish to answer"], "Man"),
            ("Man", ["Male", "Female", "Decline to self-identify"], "Male"),
            ("Female", ["Man", "Woman", "Non-binary"], "Woman"),
            ("Male", ["Cisgender man", "Cisgender woman", "Transgender"], "Cisgender man"),
            ("No", ["Yes, I will require sponsorship", "No, I do not require sponsorship"], "No, I do not require sponsorship"),
            ("Yes", ["Yes, I am authorized", "No, I am not"], "Yes, I am authorized"),
            ("Asian", ["White (Not Hispanic or Latino)", "Asian (Not Hispanic or Latino)", "Hispanic or Latino"], "Asian (Not Hispanic or Latino)"),
            ("I am not a veteran", ["I am a veteran", "I am not a protected veteran", "I don't wish to answer"], "I am not a protected veteran"),
            ("No", ["Yes, I have a disability, or have had one in the past", "No, I do not have a disability and have not had one in the past", "I do not want to answer"],
             "No, I do not have a disability and have not had one in the past"),
            ("Prefer not to say", ["Yes", "No", "I do not want to answer"], "I do not want to answer"),
            ("Straight", ["Heterosexual", "Gay or Lesbian", "Bisexual"], "Heterosexual"),
            ("Hispanic", ["Hispanic or Latinx", "Not Hispanic or Latinx"], "Hispanic or Latinx"),
            ("He/Him", ["He/Him/His", "She/Her/Hers", "They/Them/Theirs"], "He/Him/His"),
        ]
        for (value, options, want) in cases {
            XCTAssertEqual(FormMatcher.bestOption(value, options: options), want, "\(value) in \(options)")
        }
        // Must not pick the opposite or an unrelated option.
        XCTAssertNotEqual(FormMatcher.bestOption("Man", options: ["Woman", "Non-binary"]), "Woman")
        XCTAssertNil(FormMatcher.bestOption("Yes", options: ["Yes, full time", "Yes, part time", "No"]))   // two different yeses: ask
        XCTAssertEqual(FormMatcher.bestOptions("Asian | White", options: ["Asian (Not Hispanic or Latino)", "White (Not Hispanic or Latino)", "Black or African American"]),
                       "Asian (Not Hispanic or Latino) | White (Not Hispanic or Latino)")
    }

    func testSavedAnswersCarryAcrossWordings() {
        let saved = [(question: "Gender", answer: "Male"), (question: "Veteran Status", answer: "I am not a veteran"),
                     (question: "Race", answer: "Asian"), (question: "Will you require visa sponsorship?", answer: "No"),
                     (question: "Disability status", answer: "No")]
        XCTAssertEqual(FormMatcher.savedAnswer(label: "I identify my gender as:", saved: saved), "Male")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "Are you a protected veteran?", saved: saved), "I am not a veteran")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "I identify my race/ethnicity as (please mark all that apply):", saved: saved), "Asian")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "Do you now or in the future require immigration support or visa sponsorship to continue working in the United States?", saved: saved), "No")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "I have a disability:", saved: saved), "No")
        // Different topics stay separate.
        XCTAssertNil(FormMatcher.savedAnswer(label: "I identify my sexual orientation as:", saved: saved))
        XCTAssertNil(FormMatcher.savedAnswer(label: "Do you identify as transgender?", saved: saved))
        XCTAssertNil(FormMatcher.savedAnswer(label: "I identify as:", saved: saved))
    }

    func testMoreTopicsCarryAcross() {
        let saved = [(question: "Are you legally authorized to work in the United States?", answer: "Yes"),
                     (question: "How did you hear about us?", answer: "LinkedIn"),
                     (question: "What are your salary expectations?", answer: "$130,000"),
                     (question: "Are you willing to relocate?", answer: "Yes"),
                     (question: "What is your earliest start date?", answer: "June 2027")]
        XCTAssertEqual(FormMatcher.savedAnswer(label: "Are you currently eligible to work legally in the United States of America?", saved: saved), "Yes")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "Where did you find this job posting?", saved: saved), "LinkedIn")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "Desired salary", saved: saved), "$130,000")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "Would you be open to relocating for this role?", saved: saved), "Yes")
        XCTAssertEqual(FormMatcher.savedAnswer(label: "When are you available to start?", saved: saved), "June 2027")
        // A different country's authorization is a different question.
        XCTAssertNil(FormMatcher.savedAnswer(label: "Are you legally authorized to work in Canada?", saved: saved))
    }

    func testDerivedFacts() {
        var p = ResumeProfile()
        var a = Experience(); a.company = "A"; a.title = "Intern"; a.startDate = "2024-06"; a.endDate = "2024-12"
        var b = Experience(); b.company = "B"; b.title = "Engineer"; b.startDate = "2025-01"; b.current = true
        p.experience = [b, a]
        var e = Education(); e.degree = "BS"; e.field = "CS"; e.school = "UCSD"; e.endDate = "2027-06"
        p.education = [e]
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"
        let d = JobsAI.derivedFacts(p, today: f.date(from: "2026-01")!)
        XCTAssertEqual(d["total_months_of_work_experience"] as? Int, 18)
        XCTAssertEqual(d["most_recent_role"] as? String, "Engineer at B")
        XCTAssertEqual(d["currently_a_student"] as? Bool, true)
    }

    func testWorthSaving() {
        XCTAssertTrue(FormMatcher.worthSaving(label: "Expected salary", answer: "90000", type: "text"))
        XCTAssertFalse(FormMatcher.worthSaving(label: "Password", answer: "x", type: "password"))
        XCTAssertFalse(FormMatcher.worthSaving(label: "Social Security Number", answer: "123", type: "text"))
        XCTAssertFalse(FormMatcher.worthSaving(label: "Salary", answer: "  ", type: "text"))
    }

    func testLocationWordings() {
        for label in ["Where are you currently located?", "Location (City, State)", "Where do you currently live?",
                      "Current location", "City and state"] {
            XCTAssertEqual(FormMatcher.profileValue(label: label, profile: profile), "Boston, Massachusetts", label)
        }
        XCTAssertEqual(FormMatcher.profileValue(label: "Current city", profile: profile), "Boston")
    }

    func testRepeatedBlocksAndSplitDates() {
        var p = profile
        var e2 = Education(); e2.school = "Boston Latin School"; e2.degree = "High School Diploma"; e2.startDate = "2019-09"; e2.endDate = "2023-06"
        p.education[0].startDate = "2023-09"
        p.education.append(e2)
        var x2 = Experience(); x2.company = "Babbage & Co"; x2.title = "Tutor"; x2.startDate = "2024-01"; x2.endDate = "2024-08"
        p.experience[0].current = true; p.experience[0].startDate = "2026-05"
        p.experience.append(x2)
        XCTAssertEqual(FormMatcher.profileValue(label: "School", profile: p, section: "education", index: 1), "Boston Latin School")
        XCTAssertNil(FormMatcher.profileValue(label: "School", profile: p, section: "education", index: 2))
        XCTAssertEqual(FormMatcher.profileValue(label: "Start date month", profile: p, section: "education", index: 0), "September")
        XCTAssertEqual(FormMatcher.profileValue(label: "Start date year", profile: p, section: "education", index: 0), "2023")
        XCTAssertEqual(FormMatcher.profileValue(label: "End date year", profile: p, section: "education", index: 1), "2023")
        XCTAssertEqual(FormMatcher.profileValue(label: "Company name", profile: p, section: "experience", index: 1), "Babbage & Co")
        XCTAssertEqual(FormMatcher.profileValue(label: "Title", profile: p, section: "experience", index: 1), "Tutor")
        XCTAssertEqual(FormMatcher.profileValue(label: "End month", profile: p, section: "experience", index: 1), "August")
        XCTAssertNil(FormMatcher.profileValue(label: "End month", profile: p, section: "experience", index: 0), "current job has no end")
        XCTAssertNil(FormMatcher.profileValue(label: "Start month", profile: p), "no section: not a rule's call")
        XCTAssertEqual(FormMatcher.profileValue(label: "Graduation year", profile: p), "2027")
        // Months in whatever form the dropdown uses.
        XCTAssertEqual(FormMatcher.bestOption("September", options: ["08", "09", "10"]), "09")
        XCTAssertEqual(FormMatcher.bestOption("September", options: ["Aug", "Sep", "Oct"]), "Sep")
    }

    func testProfileKeys() {
        XCTAssertEqual(FormMatcher.profileKey(label: "Phone number"), \ResumeProfile.phone)
        XCTAssertEqual(FormMatcher.profileKey(label: "Email address"), \ResumeProfile.email)
        XCTAssertNil(FormMatcher.profileKey(label: "Full name"))
        XCTAssertNil(FormMatcher.profileKey(label: "School"))
        XCTAssertNil(FormMatcher.profileKey(label: "Where are you currently located?"))
    }

    func testClosestContainingOption() {
        let phone = ["United States Minor Outlying Islands +1", "United States +1", "United Kingdom +44"]
        XCTAssertEqual(FormMatcher.bestOption("United States", options: phone), "United States +1")
        XCTAssertEqual(FormMatcher.bestOption("Bachelor of Science in Computer Science", options: ["Bachelor", "Bachelor of Science", "Master of Science"]), "Bachelor of Science")
    }
}
