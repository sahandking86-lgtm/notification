import SwiftUI
import Combine
import UserNotifications
import AudioToolbox
import PhotosUI

struct Ping: Codable, Identifiable {
    var id = UUID().uuidString
    var sender = "Mom"
    var message = "Where are you? I need you home now."
    var date = Date().addingTimeInterval(300)
    var daily = false
    var isCall = false
    var burst = 1
}

let presets = [
    ("Mom", "Where are you? I need you home now."),
    ("Dad", "Come outside, I'm waiting in the car."),
    ("Boss", "Something urgent came up. Can you leave now?"),
    ("Cristiano", "Siuuu! Training starts soon, where are you?"),
    ("Delivery driver", "I'm at your door with the package.")
]
let followUps = ["Are you there?", "Please answer.", "??", "Call me now."]

// One photo per sender name. Anyone without a photo gets a coloured initial.
enum Pictures {
    static func url(_ name: String) -> URL {
        let key = Data(name.lowercased().utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return URL.documentsDirectory.appending(path: "photo-\(key).jpg")
    }

    static func image(_ name: String) -> UIImage {
        if let data = try? Data(contentsOf: url(name)), let saved = UIImage(data: data) { return saved }
        let colors: [UIColor] = [.systemOrange, .systemBlue, .systemGreen, .systemPurple, .systemPink, .systemTeal]
        let color = colors[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % colors.count]
        return square { _ in
            color.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 600, height: 600))
            let letter = String(name.prefix(1)).uppercased() as NSString
            let style: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 300), .foregroundColor: UIColor.white]
            let size = letter.size(withAttributes: style)
            letter.draw(at: CGPoint(x: (600 - size.width) / 2, y: (600 - size.height) / 2), withAttributes: style)
        }
    }

    static func square(_ draw: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600), format: format).image(actions: draw)
    }

    // Centre crop to a square and shrink, then keep it.
    static func save(_ data: Data, for name: String) {
        guard let image = UIImage(data: data) else { return }
        let scale = 600 / min(image.size.width, image.size.height)
        let w = image.size.width * scale, h = image.size.height * scale
        let cropped = square { _ in image.draw(in: CGRect(x: (600 - w) / 2, y: (600 - h) / 2, width: w, height: h)) }
        try? cropped.jpegData(compressionQuality: 0.85)?.write(to: url(name))
    }

    // iOS moves the attached file away, so every notification gets its own copy.
    static func attachment(_ name: String) -> UNNotificationAttachment? {
        let copy = URL.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        do {
            try image(name).jpegData(compressionQuality: 0.85)?.write(to: copy)
            return try UNNotificationAttachment(identifier: "photo", url: copy, options: nil)
        } catch { return nil }
    }
}

struct Avatar: View {
    let name: String
    let version: Int   // a new number forces a redraw
    var size: CGFloat = 40
    var body: some View {
        Image(uiImage: Pictures.image(name)).resizable().scaledToFill()
            .frame(width: size, height: size).clipShape(Circle())
    }
}

struct PhotoRow: View {
    @EnvironmentObject var store: Store
    let name: String
    @State var pick: PhotosPickerItem?
    @State var picking = false

    var body: some View {
        Button { picking = true } label: {
            HStack {
                Avatar(name: name, version: store.photoVersion)
                Text("Choose photo for \(name)")
            }
        }
        .photosPicker(isPresented: $picking, selection: $pick, matching: .images)
        .onChange(of: pick) { _, item in
            guard let item else { return }
            let person = name
            Task { @MainActor in
                if let data = try? await item.loadTransferable(type: Data.self) {
                    Pictures.save(data, for: person)
                    store.photoChanged(person)
                }
                pick = nil
            }
        }
    }
}

final class Store: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var pings: [Ping] = [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(pings), forKey: "sahandnotif.pings") }
    }
    @Published var call: Ping?
    @Published var photoVersion = 0
    @Published var status = "Asking for permission…"
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "sahandnotif.pings"),
           let saved = try? JSONDecoder().decode([Ping].self, from: data) { pings = saved }
        center.delegate = self
    }

    func askPermission() {
        center.requestAuthorization(options: [.alert, .sound]) { ok, error in
            self.report(ok ? "Notifications allowed." :
                "Notifications are off. \(error?.localizedDescription ?? "Turn them on in iOS Settings.")")
        }
    }

    func report(_ text: String) { DispatchQueue.main.async { self.status = text } }

    // Own prefix: inside LiveContainer the notification list is shared between apps.
    private func ids(_ p: Ping) -> [String] { (0..<5).map { "sahandnotif.\(p.id).\($0)" } }

    func cancel(_ p: Ping) {
        center.removePendingNotificationRequests(withIdentifiers: ids(p))
        pings.removeAll { $0.id == p.id }
    }

    func schedule(_ ping: Ping) {
        var p = ping
        if !p.daily && p.date <= Date() { p.date = Date().addingTimeInterval(10) }
        cancel(p)
        pings.append(p)
        pings.sort { $0.date < $1.date }
        for i in 0..<(p.isCall ? 1 : p.burst) {
            let content = UNMutableNotificationContent()
            content.title = p.sender
            content.body = p.isCall ? "Incoming call" : (i == 0 ? p.message : followUps[i - 1])
            content.sound = .default
            if let photo = Pictures.attachment(p.sender) { content.attachments = [photo] }
            content.userInfo = ["call": p.isCall, "sender": p.sender]
            let fire = p.date.addingTimeInterval(Double(i) * 8)
            let trigger: UNNotificationTrigger = p.daily
                ? UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.hour, .minute, .second], from: fire), repeats: true)
                : UNTimeIntervalNotificationTrigger(timeInterval: max(1, fire.timeIntervalSinceNow), repeats: false)
            center.add(UNNotificationRequest(identifier: ids(p)[i], content: content, trigger: trigger)) { error in
                if let error { self.report("Could not schedule: \(error.localizedDescription)") }
            }
        }
    }

    // Waiting alerts still hold the old picture, so schedule them again.
    func photoChanged(_ name: String) {
        photoVersion += 1
        for p in pings where p.sender.lowercased() == name.lowercased() && (p.daily || p.date > Date()) {
            schedule(p)
        }
    }

    func checkStatus() {
        center.getNotificationSettings { settings in
            self.center.getPendingNotificationRequests { list in
                let n = list.filter { $0.identifier.hasPrefix("sahandnotif.") }.count
                let allowed = settings.authorizationStatus == .authorized ? "allowed" : "NOT allowed"
                let banners = settings.alertSetting == .enabled ? "on" : "OFF"
                self.report("Notifications \(allowed), banners \(banners), \(n) waiting (iOS limit 64).")
            }
        }
    }

    private func openCall(_ n: UNNotification) -> Bool {
        let info = n.request.content.userInfo
        guard info["call"] as? Bool == true else { return false }
        DispatchQueue.main.async { self.call = Ping(sender: info["sender"] as? String ?? "Unknown") }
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

// The delegate must exist at launch, or a tap that opens the app can be missed.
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
        WindowGroup { ContentView().environmentObject(appDelegate.store).tint(.orange) }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var who = 0
    @State private var asCall = false
    @State private var editing: Ping?

    func quick(_ seconds: Double) {
        store.schedule(Ping(sender: presets[who].0, message: presets[who].1,
                            date: Date().addingTimeInterval(seconds), isCall: asCall))
    }

    func when(_ p: Ping) -> String {
        if p.daily { return "Daily at " + p.date.formatted(date: .omitted, time: .shortened) }
        return p.date > Date() ? p.date.formatted(date: .abbreviated, time: .shortened) : "Sent. Tap to reuse."
    }

    var exitSection: some View {
                Section("Get me out") {
                    Picker("From", selection: $who) {
                        ForEach(presets.indices, id: \.self) { Text(presets[$0].0).tag($0) }
                    }
                    PhotoRow(name: presets[who].0)
                    Toggle("As a phone call", isOn: $asCall)
                    HStack {
                        ForEach([10, 60, 300, 900], id: \.self) { s in
                            Button(s < 60 ? "\(s) s" : "\(s / 60) min") { quick(Double(s)) }
                                .buttonStyle(.borderedProminent)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    Button("Surprise me within an hour") { quick(.random(in: 60...3600)) }
                }
    }

    var scheduledSection: some View {
                Section("Scheduled") {
                    if store.pings.isEmpty { Text("Nothing yet. Tap + to plan a message.") }
                    ForEach(store.pings) { p in
                        Button { editing = p } label: {
                            HStack {
                                Avatar(name: p.sender, version: store.photoVersion)
                                VStack(alignment: .leading) {
                                    Text(p.sender).font(.headline)
                                    Text(p.isCall ? "Phone call" : p.message).lineLimit(1)
                                    Text(when(p)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                        .swipeActions { Button("Delete", role: .destructive) { store.cancel(p) } }
                    }
                }
    }

    var statusSection: some View {
                Section {
                    Button("Check notification status") { store.checkStatus() }
                    Button("Cancel all", role: .destructive) { store.pings.forEach(store.cancel) }
                } footer: { Text(store.status) }
    }

    var body: some View {
        NavigationStack {
            Form {
                exitSection
                scheduledSection
                statusSection
            }
            .navigationTitle("Sahand Notification")
            .toolbar { Button("Add", systemImage: "plus") { editing = Ping() } }
            .sheet(item: $editing) { EditView(ping: $0) }
            .fullScreenCover(item: $store.call) { CallView(ping: $0) }
        }
    }
}

struct EditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var ping: Ping

    var body: some View {
        NavigationStack {
            Form {
                TextField("From", text: $ping.sender)
                if !ping.sender.isEmpty { PhotoRow(name: ping.sender) }
                TextField("Message", text: $ping.message, axis: .vertical)
                DatePicker("When", selection: $ping.date)
                Toggle("Repeat daily", isOn: $ping.daily)
                Toggle("Phone call", isOn: $ping.isCall)
                if !ping.isCall {
                    Stepper("Messages in a row: \(ping.burst)", value: $ping.burst, in: 1...5)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { store.schedule(ping); dismiss() }
                }
            }
        }
    }
}

struct CallView: View {
    let ping: Ping
    @Environment(\.dismiss) var dismiss
    @State var answered: Date?
    let ring = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    func round(_ icon: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title).frame(width: 76, height: 76)
                .background(color, in: Circle())
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Avatar(name: ping.sender, version: 0, size: 140).padding(.top, 60)
                Text(ping.sender).font(.largeTitle)
                if let answered { Text(answered, style: .timer) } else { Text("incoming call") }
                Spacer()
                HStack(spacing: 100) {
                    round("phone.down.fill", .red) { dismiss() }
                    if answered == nil { round("phone.fill", .green) { answered = Date() } }
                }
                .padding(.bottom, 40)
            }
            .foregroundStyle(.white)
        }
        .onReceive(ring) { _ in if answered == nil { AudioServicesPlayAlertSound(1005) } }
    }
}
