import AVFAudio
import DeskCore
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Desktop.shared.start()
        return true
    }
    func application(_ a: UIApplication, configurationForConnecting s: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // iOS 18 to 26 deliver the external display here; iOS 27 uses the scene accessory in PhoneController.
        s.role == .windowExternalDisplayNonInteractive ? Self.displayConfiguration(s.role) : {
            let c = UISceneConfiguration(name: "Phone", sessionRole: s.role); c.delegateClass = PhoneScene.self; return c
        }()
    }
    static func displayConfiguration(_ role: UISceneSession.Role) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Display", sessionRole: role); c.delegateClass = DisplayScene.self; return c
    }
}

final class PhoneScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo s: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        #if targetEnvironment(macCatalyst)
        w.rootViewController = PreviewController()
        ws.sizeRestrictions?.minimumSize = CGSize(width: 1340, height: 700)
        #else
        w.rootViewController = PhoneController()
        #endif
        w.makeKeyAndVisible(); window = w
        open(options.urlContexts)
    }
    func scene(_ scene: UIScene, openURLContexts c: Set<UIOpenURLContext>) { open(c) }
    private func open(_ c: Set<UIOpenURLContext>) { for u in c { if let f = try? Files.importFile(u.url) { Desktop.shared.open(f) } } }
    func sceneDidEnterBackground(_ scene: UIScene) { Desktop.shared.save() }
    func sceneWillResignActive(_ scene: UIScene) { Desktop.shared.router.setModifiers([]) }
}

/// Hosts the desktop on the external display. The desktop view itself is reused across reconnects.
final class DisplayScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    static let changed = Notification.Name("DeskDisplayChanged")
    private static var live: Set<ObjectIdentifier> = []
    static var connected: Int { live.count }

    func scene(_ scene: UIScene, willConnectTo s: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        // The system picks the video mode. Changing it here restarts the cable link, which some monitors answer by disconnecting.
        ws.screen.overscanCompensation = .none
        let w = UIWindow(windowScene: ws)
        w.rootViewController = DesktopHost(); w.isHidden = false; window = w
        Self.live.insert(ObjectIdentifier(scene))
        let m = ws.screen.currentMode?.size ?? .zero, b = ws.screen.bounds.size
        DisplayLog.add("connected \(Int(b.width))x\(Int(b.height)) points at \(ws.screen.scale)x, mode \(Int(m.width))x\(Int(m.height)), \(ws.screen.maximumFramesPerSecond) Hz, \(DisplayLog.wireless ? "AirPlay" : "cable")")
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
    func sceneWillEnterForeground(_ scene: UIScene) { DisplayLog.add("shown"); (window?.rootViewController as? DesktopHost)?.attach() }
    func sceneDidEnterBackground(_ scene: UIScene) { DisplayLog.add("hidden by iOS"); Desktop.shared.save() }
    func sceneDidDisconnect(_ scene: UIScene) {
        window?.isHidden = true; window = nil; Self.live.remove(ObjectIdentifier(scene))
        DisplayLog.add("disconnected, app \(UIApplication.shared.applicationState == .active ? "active" : "not active"), heat level \(ProcessInfo.processInfo.thermalState.rawValue), battery \(Int(UIDevice.current.batteryLevel * 100))%")
        Desktop.shared.save()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

/// A short record of display events, so a dropped connection can be diagnosed from the phone.
enum DisplayLog {
    private static let key = "displayLog"
    static var text: String { (UserDefaults.standard.stringArray(forKey: key) ?? []).joined(separator: "\n") }
    static func add(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss"
        UserDefaults.standard.set(((UserDefaults.standard.stringArray(forKey: key) ?? []) + ["\(f.string(from: Date())) \(s)"]).suffix(60).map { $0 }, forKey: key)
    }
    /// AirPlay sends each frame over Wi-Fi, so less detail means less delay. iOS only reveals this through the audio route.
    static var wireless: Bool { AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay } }
}

/// Lays the desktop out at the chosen scale inside whatever space it is given.
final class DesktopHost: UIViewController {
    /// Simulated display size when previewing; nil uses the real one.
    var fixedSize: CGSize?
    override var prefersStatusBarHidden: Bool { true }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black; view.clipsToBounds = true
        NotificationCenter.default.addObserver(self, selector: #selector(relayout), name: Settings.changed, object: nil)
    }
    override func viewWillAppear(_ a: Bool) { super.viewWillAppear(a); attach() }
    func attach() { if Desktop.shared.view.superview !== view { view.addSubview(Desktop.shared.view); view.setNeedsLayout() } }
    @objc private func relayout() { view.setNeedsLayout() }
    override func viewIsAppearing(_ a: Bool) { super.viewIsAppearing(a); view.setNeedsLayout() }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let d = Desktop.shared.view, d.superview === view, view.bounds.width > 0 else { return }
        let real = fixedSize ?? view.bounds.size
        let screen = view.window?.windowScene?.screen.scale ?? 1
        // A desktop 1080 points tall: one to one on a 1080p panel, sharper text on anything larger.
        let base = fixedSize != nil ? 1 : max(real.height / 1080, 0.75)
        let s = base * Settings.shared.scale
        let size = CGSize(width: (real.width / s).rounded(), height: (real.height / s).rounded())
        d.transform = .identity
        d.bounds = CGRect(origin: .zero, size: size)
        d.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let fit = min(view.bounds.width / size.width, view.bounds.height / size.height)
        d.transform = CGAffineTransform(scaleX: fit, y: fit)
        // Draw at the panel's real pixels; otherwise everything is drawn small and stretched.
        d.setRendering(scale: Settings.shared.smooth ? 1 : fit * screen)
        d.setNeedsLayout()
    }
}

#if targetEnvironment(macCatalyst)
/// Mac Catalyst development harness: the desktop beside the phone controls.
final class PreviewController: UIViewController {
    private let host = DesktopHost(), phone = PhoneController()
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .darkGray
        host.fixedSize = CGSize(width: 1280, height: 720)
        for c in [host, phone] as [UIViewController] { addChild(c); view.addSubview(c.view); c.didMove(toParent: self) }
        let touch = DirectTouchView(); touch.frame = .zero; view.addSubview(touch); self.touch = touch
    }
    private var touch: DirectTouchView!
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let pw: CGFloat = 330, w = view.bounds.width - pw
        phone.view.frame = CGRect(x: w, y: 0, width: pw, height: view.bounds.height)
        host.view.frame = CGRect(x: 0, y: 0, width: w, height: view.bounds.height); touch.frame = host.view.frame
    }
    override func viewDidAppear(_ a: Bool) {
        super.viewDidAppear(a)
        if let dir = ProcessInfo.processInfo.environment["DESKPHONE_SELFTEST"] { Task { await SelfTest.run(output: URL(fileURLWithPath: dir)) } }
    }
}
#endif
