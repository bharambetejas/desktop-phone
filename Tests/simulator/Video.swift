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
        let c = WKWebViewConfiguration(); c.mediaTypesRequiringUserActionForPlayback = []; c.allowsInlineMediaPlayback = true; c.defaultWebpagePreferences.preferredContentMode = ProcessInfo.processInfo.environment["MODE"] == "mobile" ? .mobile : .desktop
        if ProcessInfo.processInfo.environment["AD_SCRIPT"] == "1" { c.userContentController.addUserScript(WKUserScript(source: adScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)) }
        let web = WKWebView(frame: CGRect(x: 0, y: 60, width: 1200, height: 800), configuration: c); v.view.addSubview(web)
        web.load(URLRequest(url: URL(string: ProcessInfo.processInfo.environment["PAGE"] ?? "https://www.youtube.com/watch?v=aqz-KE-bpKQ")!))
        Task {
            try? await Task.sleep(for: .seconds(15))
            // The same kind of scripted click the desktop pointer makes.
            _ = try? await web.evaluateJavaScript("(()=>{const v=document.querySelector('video');if(v?.paused)(document.querySelector('.ytp-large-play-button,.ytp-play-button')||v).click();v?.play?.().catch(e=>window.why=String(e));return 1})()")
            try? await Task.sleep(for: .seconds(20))
            let r = try? await web.evaluateJavaScript("(()=>{const p=document.querySelector('.html5-video-player'),v=document.querySelector('video'),q=window.ytInitialPlayerResponse?.playabilityStatus;return ['status '+q?.status+' '+(q?.reason||''),'streams '+(window.ytInitialPlayerResponse?.streamingData?.adaptiveFormats?.length??'none'),'hls '+!!window.ytInitialPlayerResponse?.streamingData?.hlsManifestUrl,'visible '+document.visibilityState,'MSE '+!!window.MediaSource,'managed '+!!window.ManagedMediaSource,'time '+v?.currentTime,'paused '+v?.paused,'ready '+v?.readyState,'media error '+(v?.error?.message||'none'),'play() '+(window.why||'ok'),'player '+p?.className?.match(/(unstarted|playing|paused|buffering|ended)-mode/)?.[0],'ad '+p?.classList.contains('ad-showing'),'message '+(document.querySelector('.ytp-error-content,#reason')?.innerText||'none'),document.title,navigator.userAgent].join(' | ')})()")
            FileHandle.standardError.write(Data("RESULT \(r ?? "nil")\n".utf8))
        }
    }
}
