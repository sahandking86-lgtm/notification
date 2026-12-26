import SwiftUI
import Combine
import UserNotifications
import AudioToolbox

let palette: [Color] = [.orange, .pink, .purple, .indigo, .blue, .teal, .green, .red]

struct Persona: Codable, Identifiable {
    var id = UUID().uuidString
    var name = ""
    var emoji = "🙂"
    var hue = 0
    var lines = [""]
    var color: Color { palette[hue % palette.count] }
}

struct Ping: Codable, Identifiable {
    var id = UUID().uuidString
    var who = ""
    var lines = [""]
    var date = Date().addingTimeInterval(300)
    var daily = false
    var isCall = false
    var sent: Bool { !daily && date <= Date() }
    var next: Date {
        guard daily else { return date }
        let time = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return Calendar.current.nextDate(after: Date(), matching: time, matchingPolicy: .nextTime) ?? date
    }
    var order: Date { sent ? .distantFuture : next }
}

// Fixed ids, so saved messages still find these characters after a relaunch.
let starters = [
    Persona(id: "mom", name: "Mom", emoji: "💐", hue: 1, lines: ["Where are you?", "I need you home now."]),
    Persona(id: "boss", name: "Boss", emoji: "💼", hue: 3, lines: ["Something urgent came up.", "Can you leave now?"]),
    Persona(id: "cr7", name: "Cristiano", emoji: "⚽️", hue: 7, lines: ["Siuuu!", "Training starts soon.", "Where are you?"])
]

func loadValue<T: Decodable>(_ key: String) -> T? {
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
}

func storeValue<T: Encodable>(_ value: T, _ key: String) {
    UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
}

final class Store: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var people: [Persona] = loadValue("sn2.people") ?? starters {
        didSet { storeValue(people, "sn2.people") }
    }
    @Published var pings: [Ping] = loadValue("sn2.pings") ?? [] {
        didSet { storeValue(pings, "sn2.pings") }
    }
    @Published var call: Persona?
    @Published var status = "Asking for permission…"
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
        // Alerts from the old version cannot be edited here, so remove them.
        center.getPendingNotificationRequests { list in
            let old = list.map(\.identifier).filter { $0.hasPrefix("sahandnotif.") }
            self.center.removePendingNotificationRequests(withIdentifiers: old)
        }
    }

    func askPermission() {
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            self.report(ok ? "Notifications allowed." : "Notifications are off. Turn them on in iOS Settings.")
        }
    }

    func report(_ text: String) { DispatchQueue.main.async { self.status = text } }

    func person(_ id: String) -> Persona {
        people.first { $0.id == id } ?? people.first ?? Persona(name: "Someone")
    }

    private func ids(_ p: Ping) -> [String] { (0..<5).map { "sn2.\(p.id).\($0)" } }

    func cancel(_ p: Ping) {
        center.removePendingNotificationRequests(withIdentifiers: ids(p))
        pings.removeAll { $0.id == p.id }
    }

    func save(_ ping: Ping) {
        cancel(ping)
        var p = ping
        p.lines = p.lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if p.lines.isEmpty { p.lines = ["Call me."] }
        if p.sent { p.date = Date().addingTimeInterval(10) }
        pings.append(p)
        arm(p)
    }

    func save(_ persona: Persona) {
        if let i = people.firstIndex(where: { $0.id == persona.id }) { people[i] = persona }
        else { people.append(persona) }
        for p in pings where p.who == persona.id && !p.sent { arm(p) }
    }

    func delete(_ persona: Persona) {
        for p in pings where p.who == persona.id { cancel(p) }
        people.removeAll { $0.id == persona.id }
    }

    private func arm(_ p: Ping) {
        let who = person(p.who)
        let lines = p.isCall ? ["Incoming call"] : p.lines
        for (i, line) in lines.prefix(5).enumerated() {
            let content = UNMutableNotificationContent()
            content.title = who.name
            content.body = line
            content.sound = .default
            content.threadIdentifier = who.id
            content.userInfo = ["call": p.isCall, "who": who.id]
            let fire = p.date.addingTimeInterval(Double(i) * 8)
            let trigger: UNNotificationTrigger = p.daily
                ? UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.hour, .minute, .second], from: fire), repeats: true)
                : UNTimeIntervalNotificationTrigger(timeInterval: max(1, fire.timeIntervalSinceNow), repeats: false)
            center.add(UNNotificationRequest(identifier: ids(p)[i], content: content, trigger: trigger)) { error in
                if let error { self.report("Could not schedule: \(error.localizedDescription)") }
            }
        }
    }

    func checkStatus() {
        center.getNotificationSettings { settings in
            self.center.getPendingNotificationRequests { list in
                let n = list.filter { $0.identifier.hasPrefix("sn2.") }.count
                let allowed = settings.authorizationStatus == .authorized ? "allowed" : "NOT allowed"
                self.report("Notifications \(allowed), \(n) waiting (iOS limit 64).")
            }
        }
    }

    private func openCall(_ n: UNNotification) -> Bool {
        let info = n.request.content.userInfo
        guard info["call"] as? Bool == true else { return false }
        let id = info["who"] as? String ?? ""
        DispatchQueue.main.async { self.call = self.person(id) }
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done(openCall(notification) ? [] : [.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        _ = openCall(response.notification)
        done()
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    let store = Store()
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        store.askPermission()
        return true
    }
}

@main
struct SahandNotificationApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup { RootView().environmentObject(appDelegate.store).fontDesign(.rounded) }
    }
}

extension View {
    func card() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
    func page() -> some View { background(Color(.systemGroupedBackground)) }
}

struct Face: View {
    let p: Persona
    var size: CGFloat = 44
    var body: some View {
        Text(p.emoji).font(.system(size: size * 0.5))
            .frame(width: size, height: size)
            .background(p.color.gradient, in: Circle())
    }
}

struct Chips: View {
    let people: [Persona]
    @Binding var selected: String
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(people) { p in
                    Button { selected = p.id } label: {
                        VStack(spacing: 8) {
                            Face(p: p, size: 54)
                                .overlay(Circle().stroke(p.color, lineWidth: selected == p.id ? 3 : 0).padding(-5))
                            Text(p.name).font(.caption).lineLimit(1)
                        }
                        .frame(width: 70).padding(.top, 6).opacity(selected == p.id ? 1 : 0.5)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// Each bubble is one notification, so every message can say something different.
struct Bubbles: View {
    @Binding var lines: [String]
    let color: Color

    func line(_ i: Int) -> Binding<String> {
        Binding(get: { i < lines.count ? lines[i] : "" }, set: { if i < lines.count { lines[i] = $0 } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(lines.indices, id: \.self) { i in
                HStack {
                    TextField("Message \(i + 1)", text: line(i), axis: .vertical)
                        .padding(12)
                        .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    if lines.count > 1 {
                        Button { lines.remove(at: i) } label: { Image(systemName: "minus.circle.fill") }
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if lines.count < 5 {
                Button("Add another message", systemImage: "plus.bubble.fill") { lines.append("") }.tint(color)
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        TabView {
            TodayView().tabItem { Label("Today", systemImage: "clock.fill") }
            PeopleView().tabItem { Label("Characters", systemImage: "person.2.fill") }
        }
        .tint(.indigo)
        .fullScreenCover(item: $store.call) { CallView(person: $0) }
    }
}

struct TodayView: View {
    @EnvironmentObject var store: Store
    @State var who = ""
    @State var asCall = false
    @State var editing: Ping?

    var selected: Persona { store.person(who) }

    func quick(_ seconds: Double) {
        store.save(Ping(who: selected.id, lines: selected.lines, date: Date().addingTimeInterval(seconds), isCall: asCall))
    }

    var exitCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Get me out").font(.title2.bold())
            Chips(people: store.people, selected: Binding(get: { selected.id }, set: { who = $0 }))
            Toggle("Make it a phone call", isOn: $asCall)
            HStack {
                ForEach([10, 60, 300], id: \.self) { s in
                    Button { quick(Double(s)) } label: {
                        Text(s < 60 ? "\(s) sec" : "\(s / 60) min").bold().frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
        }
        .tint(selected.color)
        .card()
    }

    func dayLabel(_ p: Ping) -> String {
        if p.daily { return "daily" }
        if p.sent { return "sent" }
        return p.date.formatted(.dateTime.month().day())
    }

    func row(_ p: Ping) -> some View {
        let person = store.person(p.who)
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .trailing) {
                Text(p.next.formatted(date: .omitted, time: .shortened)).font(.subheadline.bold())
                Text(dayLabel(p)).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(width: 68, alignment: .trailing).padding(.top, 16)
            VStack(spacing: 4) {
                Circle().fill(person.color).frame(width: 12, height: 12).padding(.top, 20)
                Rectangle().fill(person.color.opacity(0.3)).frame(width: 2)
            }
            Button { editing = p } label: {
                HStack(spacing: 12) {
                    Face(p: person)
                    VStack(alignment: .leading) {
                        Text(person.name).bold()
                        Text(p.isCall ? "Phone call" : p.lines.first ?? "").lineLimit(1).foregroundStyle(.secondary)
                        if p.lines.count > 1 && !p.isCall {
                            Text("+\(p.lines.count - 1) more").font(.caption).foregroundStyle(person.color)
                        }
                    }
                }
                .card()
            }
            .buttonStyle(.plain)
            .contextMenu { Button("Delete", role: .destructive) { store.cancel(p) } }
        }
        .fixedSize(horizontal: false, vertical: true)
        .opacity(p.sent ? 0.5 : 1)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    exitCard
                    if store.pings.isEmpty {
                        Text("Your day is quiet. Tap + to plan a message.").foregroundStyle(.secondary).card()
                    }
                    ForEach(store.pings.sorted { $0.order < $1.order }) { row($0) }
                    Button("Check notifications") { store.checkStatus() }
                    Text(store.status).font(.footnote).foregroundStyle(.secondary)
                }
                .padding()
            }
            .page()
            .navigationTitle("Today")
            .toolbar {
                Button("New", systemImage: "plus") { editing = Ping(who: selected.id, lines: selected.lines) }
            }
            .sheet(item: $editing) { Composer(ping: $0) }
        }
    }
}

struct PeopleView: View {
    @EnvironmentObject var store: Store
    @State var editing: Persona?
    @State var writing: Ping?

    func cell(_ p: Persona) -> some View {
        let count = store.pings.filter { $0.who == p.id && !$0.sent }.count
        return VStack(spacing: 10) {
            Button { editing = p } label: {
                VStack(spacing: 8) {
                    Face(p: p, size: 76)
                    Text(p.name).font(.headline).lineLimit(1)
                    Text("\(count) planned").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            Button("Schedule") { writing = Ping(who: p.id, lines: p.lines) }
                .buttonStyle(.borderedProminent).tint(p.color)
                .frame(maxWidth: .infinity)
        }
        .card()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                    ForEach(store.people) { cell($0) }
                }
                .padding()
            }
            .page()
            .navigationTitle("Characters")
            .toolbar { Button("New", systemImage: "plus") { editing = Persona() } }
            .sheet(item: $editing) { PersonEditor(person: $0) }
            .sheet(item: $writing) { Composer(ping: $0) }
        }
    }
}

struct Composer: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var ping: Ping

    var timing: some View {
        VStack(spacing: 12) {
            DatePicker("When", selection: $ping.date)
            Toggle("Every day", isOn: $ping.daily)
            Toggle("Phone call", isOn: $ping.isCall)
        }
        .card()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Chips(people: store.people, selected: $ping.who).card()
                    if !ping.isCall {
                        Bubbles(lines: $ping.lines, color: store.person(ping.who).color).card()
                    }
                    timing
                    Text("Messages arrive 8 seconds apart. A past time sends in 10 seconds.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if store.pings.contains(where: { $0.id == ping.id }) {
                        Button("Delete", role: .destructive) { store.cancel(ping); dismiss() }
                    }
                }
                .padding()
            }
            .page()
            .navigationTitle("Message")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: ping.who) { old, new in
                if ping.lines == store.person(old).lines { ping.lines = store.person(new).lines }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { store.save(ping); dismiss() } }
            }
        }
    }
}

struct PersonEditor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var person: Persona
    let emojis = ["🙂", "💐", "👨", "👵", "💼", "⚽️", "📦", "❤️", "👑", "🐱", "🎮", "🏫"]

    var look: some View {
        VStack(spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(), count: 6), spacing: 10) {
                ForEach(emojis, id: \.self) { e in Button(e) { person.emoji = e }.font(.title) }
            }
            TextField("Or type your own emoji", text: Binding(get: { "" }, set: { if let c = $0.last { person.emoji = String(c) } }))
                .multilineTextAlignment(.center)
            HStack {
                ForEach(palette.indices, id: \.self) { i in
                    Button { person.hue = i } label: {
                        Circle().fill(palette[i]).frame(height: 30)
                            .overlay { if person.hue == i { Image(systemName: "checkmark").foregroundStyle(.white) } }
                    }
                }
            }
        }
        .card()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 12) {
                        Face(p: person, size: 100)
                        TextField("Name", text: $person.name).font(.title2.bold()).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).card()
                    look
                    VStack(alignment: .leading) {
                        Text("Usual messages").font(.headline)
                        Bubbles(lines: $person.lines, color: person.color)
                    }
                    .card()
                    if store.people.count > 1 && store.people.contains(where: { $0.id == person.id }) {
                        Button("Delete character", role: .destructive) { store.delete(person); dismiss() }
                    }
                }
                .padding()
            }
            .page()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { store.save(person); dismiss() }.disabled(person.name.isEmpty)
                }
            }
        }
    }
}

struct CallView: View {
    let person: Persona
    @Environment(\.dismiss) var dismiss
    @State var answered: Date?
    @State var pulse = false
    let ring = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    func key(_ icon: String, _ color: Color, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.title).frame(width: 76, height: 76).background(color, in: Circle())
                Text(label).font(.footnote)
            }
        }
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [person.color, .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 14) {
                Face(p: person, size: 140)
                    .overlay(Circle().stroke(.white.opacity(pulse ? 0 : 0.7), lineWidth: 3).scaleEffect(pulse ? 1.6 : 1))
                    .padding(.top, 80)
                Text(person.name).font(.largeTitle.bold())
                if let answered { Text(answered, style: .timer) } else { Text("Incoming call") }
                Spacer()
                HStack(spacing: 90) {
                    key("phone.down.fill", .red, answered == nil ? "Decline" : "End") { dismiss() }
                    if answered == nil { key("phone.fill", .green, "Accept") { answered = Date() } }
                }
                .padding(.bottom, 30)
            }
            .foregroundStyle(.white)
        }
        .onAppear { withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true } }
        .onReceive(ring) { _ in if answered == nil { AudioServicesPlayAlertSound(1005) } }
    }
}
