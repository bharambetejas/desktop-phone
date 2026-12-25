import UIKit
import WebKit

/// Loads a YouTube video the way the desktop browser does and prints how far it got.
@main final class App: UIResponder, UIApplicationDelegate {
    func application(_ a: UIApplication, configurationForConnecting s: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: nil, sessionRole: s.role); c.delegateClass = Scene.self; return c
    }
}
final class Scene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo s: UISceneSession, options: UIScene.ConnectionOptions) {
        let w = UIWindow(windowScene: scene as! UIWindowScene), v = UIViewController(); w.rootViewController = v; w.makeKeyAndVisible(); window = w
        let c = WKWebViewConfiguration(); c.mediaTypesRequiringUserActionForPlayback = []; c.allowsInlineMediaPlayback = true; c.defaultWebpagePreferences.preferredContentMode = .desktop
        if ProcessInfo.processInfo.environment["AD_SCRIPT"] == "1" { c.userContentController.addUserScript(WKUserScript(source: adScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)) }
        let web = WKWebView(frame: CGRect(x: 0, y: 60, width: 1200, height: 800), configuration: c); v.view.addSubview(web)
        web.load(URLRequest(url: URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ")!))
        Task {
            try? await Task.sleep(for: .seconds(30))
            let r = try? await web.evaluateJavaScript("(()=>{const p=document.querySelector('.html5-video-player'),v=p?.querySelector('video');return ['MSE '+!!window.MediaSource,'managed '+!!window.ManagedMediaSource,'time '+v?.currentTime,'paused '+v?.paused,'ad '+p?.classList.contains('ad-showing'),'message '+(document.querySelector('.ytp-error-content,#reason')?.innerText||'none'),document.title,navigator.userAgent].join(' | ')})()")
            FileHandle.standardError.write(Data("RESULT \(r ?? "nil")\n".utf8))
        }
    }
}
