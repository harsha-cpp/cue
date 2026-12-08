import Foundation

/// Chooses the app carrying the interview when the audio source is Automatic.
/// It never picks All system audio on its own: that capture stays an explicit choice.
enum CallAppDetection {
    enum Kind: Int { case other = 0, browser = 1, call = 2 }

    private static let callApps: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.cisco.webexmeetingsapp",
        "com.webex.meetingmanager", "com.tinyspeck.slackmacgap", "com.apple.FaceTime", "com.hnc.Discord",
        "com.skype.skype", "com.openai.chat", "com.anthropic.claudefordesktop", "com.amazon.Amazon-Chime",
        "net.whatsapp.WhatsApp", "desktop.WhatsApp", "ru.keepcoder.Telegram", "com.tdesktop.Telegram",
        "com.logmein.GoToMeeting", "com.bluejeansnet.Blue", "com.ringcentral.glip", "com.lark.video"
    ]
    // Installed web apps, such as Google Meet added from Chrome, get bundle IDs under their browser.
    private static let callAppPrefixes = ["com.google.Chrome.app.", "com.microsoft.edgemac.app.", "com.brave.Browser.app."]
    private static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "company.thebrowser.Browser",
        "company.thebrowser.dia", "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "app.zen-browser.zen", "org.chromium.Chromium"
    ]
    // Media players can be loud, but they never carry the call.
    private static let ignored: Set<String> = [
        "com.apple.Music", "com.spotify.client", "com.apple.TV", "com.apple.podcasts", "org.videolan.vlc",
        "com.apple.QuickTimePlayerX", "com.apple.iBooksX", "com.colliderli.iina", "tv.plex.desktop"
    ]

    static func kind(of id: String) -> Kind {
        if callApps.contains(id) || callAppPrefixes.contains(where: id.hasPrefix) { return .call }
        if browsers.contains(id) { return .browser }
        return .other
    }

    /// Returns the likeliest interview source, or nil when no call app or browser is available.
    /// Apps that are playing audio rank first, then call apps, then browsers.
    static func choose(from sources: [AudioSource], playing: (AudioSource) -> Bool) -> AudioSource? {
        let ranked = sources.compactMap { source -> (source: AudioSource, score: Int)? in
            guard source.id != AudioSource.system.id, source.id != AudioSource.automaticID,
                  !ignored.contains(source.id) else { return nil }
            let kind = kind(of: source.id)
            let active = playing(source)
            guard kind != .other || active else { return nil }
            return (source, (active ? 10 : 0) + kind.rawValue * 3)
        }
        return ranked.max {
            $0.score != $1.score ? $0.score < $1.score
                : $0.source.name.localizedCaseInsensitiveCompare($1.source.name) == .orderedDescending
        }?.source
    }
}
