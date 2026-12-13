import SwiftUI

struct ProfileSetupView: View {
    @Environment(Session.self) private var session
    @State private var name = ""
    @State private var gender: String?
    @State private var birth = Calendar.current.date(byAdding: .year, value: -22, to: .now)!
    @State private var country = "IQ"
    @State private var agreed = false
    @State private var busy = false
    @State private var error: String?

    private var latestBirth: Date { Calendar.current.date(byAdding: .year, value: -18, to: .now)! }
    private var nameIssue: String? { NameRules.issue(name) }
    private var canSubmit: Bool { nameIssue == nil && gender != nil && agreed && birth <= latestBirth }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("اسم العرض", text: $name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("شنو نسميك؟") } footer: {
                    Text(name.isEmpty ? "اسم مستعار، لا تكتب اسمك الحقيقي أو رقمك." : (nameIssue ?? "اسم حلو 👌"))
                        .foregroundStyle(name.isEmpty || nameIssue == nil ? Palette.secondary : Palette.danger)
                }

                Section("الجنس") {
                    Picker("الجنس", selection: $gender) {
                        Text("شاب").tag(Optional("male"))
                        Text("بنية").tag(Optional("female"))
                    }
                    .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(.init())
                }

                Section {
                    DatePicker("تاريخ الميلاد", selection: $birth, in: ...latestBirth, displayedComponents: .date)
                    Picker("الدولة", selection: $country) {
                        ForEach(Countries.sorted, id: \.self) { Text("\(Countries.flag($0))  \(Countries.name($0))").tag($0) }
                    }
                } footer: {
                    Text("لازم عمرك ١٨ أو أكثر. الجنس وتاريخ الميلاد ما يتغيرون بعدين.")
                }

                Section {
                    Toggle("أوافق على الإرشادات والشروط", isOn: $agreed).tint(Palette.orange)
                } footer: {
                    // Links live outside the toggle so tapping them opens the page instead of switching it.
                    Text(agreementText).tint(Palette.accentText)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.background)
            .navigationTitle("ملفك")
            .safeAreaInset(edge: .bottom) {
                Button {
                    submit()
                } label: {
                    if busy { ProgressView().tint(Palette.onAccent) } else { Text("يلا نبدأ") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!canSubmit || busy).opacity(canSubmit ? 1 : 0.4)
                .padding(.horizontal, 20).padding(.bottom, 8)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("خروج") { session.signOut() } }
            }
        }
        .toast($error)
    }

    /// Built as an AttributedString so the links are real, tappable links.
    private var agreementText: AttributedString {
        let md = "اقرأ [إرشادات المجتمع](\(Links.guidelines.absoluteString)) و[شروط الاستخدام](\(Links.terms.absoluteString)). ما نتسامح مع أي إساءة، وأي مخالفة تؤدي لحظر الحساب."
        return (try? AttributedString(markdown: md)) ?? AttributedString(md)
    }

    private func submit() {
        guard let gender else { return }
        busy = true
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        Task {
            do {
                try await API.call("completeOnboarding", [
                    "displayName": name.trimmingCharacters(in: .whitespaces), "gender": gender,
                    "country": country, "birthDate": f.string(from: birth),
                ])
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

/// Client-side hints only; the server re-validates every name.
enum NameRules {
    static func issue(_ raw: String) -> String? {
        let n = raw.trimmingCharacters(in: .whitespaces)
        if n.count < 3 { return "٣ أحرف على الأقل" }
        if n.count > 20 { return "٢٠ حرف كحد أقصى" }
        let arabic = n.range(of: "[\\u0600-\\u06FF]", options: .regularExpression) != nil
        let latin = n.range(of: "[A-Za-z]", options: .regularExpression) != nil
        if n.range(of: "^[\\u0621-\\u064A\\u06AF\\u0686\\u067E\\u06A4\\u06A9\\u06CC\\u0698\\u06D5\\u0660-\\u0669A-Za-z0-9 _.]+$", options: .regularExpression) == nil {
            return "استخدم حروف وأرقام بس"
        }
        if arabic && latin { return "لا تخلط عربي وإنگليزي" }
        if n.range(of: "\\d{4,}", options: .regularExpression) != nil { return "ممنوع أرقام بالاسم" }
        return nil
    }
}
