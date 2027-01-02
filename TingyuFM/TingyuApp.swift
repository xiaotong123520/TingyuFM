import SwiftUI
import UIKit
import ImageIO
import TingyuCore

// Kumone UI components and license texts live in TingyuFM/Kumone.

extension Color {
    static let page = Color(red: 0xFA / 255, green: 0xFA / 255, blue: 0xFB / 255)
    static let ink = Color(red: 0x1B / 255, green: 0x1B / 255, blue: 0x1F / 255)
    static let sub = Color(red: 0x8A / 255, green: 0x87 / 255, blue: 0x92 / 255)
    static let brand = Color(red: 0xE8 / 255, green: 0x32 / 255, blue: 0x4A / 255)
    static let pillDefault = Color(red: 0x5C / 255, green: 0x62 / 255, blue: 0x38 / 255)
    static let card = Color.white
    static let line = Color(red: 0xEC / 255, green: 0xEA / 255, blue: 0xEF / 255)
    static let softBrand = Color(red: 0xFD / 255, green: 0xEC / 255, blue: 0xEF / 255)

    init(rgb: (Double, Double, Double)) { self.init(red: rgb.0, green: rgb.1, blue: rgb.2) }
}

/// 收藏：存歌曲 id 到本地，歌单页按收藏顺序显示。
@MainActor final class Favorites: ObservableObject {
    @Published private(set) var ids: [String] = UserDefaults.standard.stringArray(forKey: "tingyu.favorites") ?? []
    func contains(_ track: Track) -> Bool { ids.contains(track.id) }
    func toggle(_ track: Track) {
        if let i = ids.firstIndex(of: track.id) { ids.remove(at: i) } else { ids.append(track.id) }
        UserDefaults.standard.set(ids, forKey: "tingyu.favorites")
    }
}

/// 封面加载：自己拉、自己缓存、失败重试，并能取封面平均色给播放页上色。
struct CoverImage: View {
    let url: URL?
    var pixels = 640
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.88, green: 0.86, blue: 0.92),
                                    Color(red: 0.78, green: 0.76, blue: 0.85)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let shown = image ?? url.flatMap({ CoverStore.shared.cached($0) }) {
                Image(uiImage: shown).resizable().scaledToFill().transition(.opacity)
            } else {
                Image(systemName: "music.note")
                    .font(.title2).foregroundStyle(.white.opacity(0.7))
            }
        }
        .clipped()
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = CoverStore.shared.cached(url) { image = hit; return }
            image = nil
            let loaded = await CoverStore.shared.load(url, pixels: pixels)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}

final class CoverStore: @unchecked Sendable {
    static let shared = CoverStore()
    private let cache = NSCache<NSURL, UIImage>()
    private let urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 128 << 20)
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.urlCache = urlCache
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
        cache.countLimit = 200
    }

    /// 磁盘缓存占用（封面等都在 Library/Caches 里）。
    static func diskCacheBytes() -> Int64 {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let files = FileManager.default.enumerator(
                at: dir, includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(
                    forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    /// 清理缓存：内存封面 + 封面磁盘缓存 + 共用网络缓存 + Library/Caches 内容。
    /// 收藏和登录存在 UserDefaults 里，不在这里动。返回实际腾出的字节数。
    func clearCache() -> Int64 {
        let before = Self.diskCacheBytes()
        cache.removeAllObjects()
        urlCache.removeAllCachedResponses()
        URLCache.shared.removeAllCachedResponses()
        if let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
           let items = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) {
            for item in items { try? FileManager.default.removeItem(at: item) }
        }
        return max(before - Self.diskCacheBytes(), 0)
    }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL, pixels: Int) async -> UIImage? {
        if let hit = cached(url) { return hit }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(Double(attempt))) }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = Self.downsample(data, pixels: pixels) else { continue }
            cache.setObject(image, forKey: url as NSURL)
            return image
        }
        return nil
    }

    private static func downsample(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cg)
    }
}

@main struct TingyuApp: App {
    @StateObject private var access = Access()
    var body: some Scene {
        WindowGroup { SessionGate(access: access).preferredColorScheme(.light).tint(.ink) }
    }
}

private struct SessionGate: View {
    @ObservedObject var access: Access
    @State private var verifying = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if access.loggedIn && !verifying {
                RootView(access: access)
                    .transition(.opacity)
            } else {
                SignInScreen(access: access, verifying: $verifying)
            }
        }
        .animation(reduceMotion || !access.loggedIn ? nil : .easeInOut(duration: 0.3),
                   value: access.loggedIn && !verifying)
        .task(id: access.loggedIn) {
            guard access.loggedIn else { return }
            await access.waitForExpiry()
        }
        .onChange(of: phase) { _, value in
            if value == .active { access.checkExpiry() }
        }
    }
}

private struct SignInScreen: View {
    @ObservedObject var access: Access
    @State private var code = ""
    @State private var revealCode = false
    @State private var sending = false
    @Binding var verifying: Bool
    @FocusState private var emailFocused: Bool
    @State private var codeFocused = false
    @State private var celebrating = false
    @State private var codeStarted: ContinuousClock.Instant?
    @State private var sentTo: String?
    @State private var resendAfter = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var loginFocus: LoginTheaterFocus? {
        if codeFocused { return .code }
        return emailFocused ? .email : nil
    }

    private var theaterMode: LoginMotion.Mode {
        if verifying { return .finishing }
        switch loginFocus {
        case .email: return .email
        case .code: return .code
        case nil: return .idle
        }
    }

    private func endEditing() {
        codeFocused = false
        emailFocused = false
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [.softBrand, .page, .white], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
                .onTapGesture { endEditing() }
            ScrollView {
                VStack(spacing: 22) {
                    Label("荔枝音乐", systemImage: "waveform")
                        .font(.title2.bold()).foregroundStyle(Color.brand)
                    if celebrating {
                        LoginTheaterView(mode: .celebrate)
                            .frame(height: LoginTheaterView.stageHeight)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("登录成功")
                    } else {
                        loginCard
                            .disabled(sending || verifying)
                            .shadow(color: .ink.opacity(0.06), radius: 22, y: 10)
                    }
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, 18).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: celebrating)
            .onChange(of: codeFocused) { _, active in
                codeStarted = active ? .now : nil
            }
            .defaultScrollAnchor(.center)
            .scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(Color.ink)
    }

    private var hasChallenge: Bool {
        sentTo == Access.normalizedEmail(access.email)
    }

    private func requestCode() {
        guard !sending, !verifying, !hasChallenge || Date() >= resendAfter else { return }
        sending = true
        endEditing()
        Task {
            let sent = await access.sendCode()
            sending = false
            guard sent else { return }
            sentTo = Access.normalizedEmail(access.email)
            resendAfter = Date().addingTimeInterval(60)
            code = ""
            revealCode = false
        }
    }

    private func submitCode() {
        guard !sending, !verifying, !access.loggedIn, code.count == 6 else { return }
        guard hasChallenge else {
            access.message = "请先向当前邮箱发送验证码"
            return
        }
        let submitted = code
        let now = ContinuousClock.now
        let needsFinale = codeStarted.map { $0.duration(to: now) < .milliseconds(6450) } ?? false
        let deadline = now.advanced(by: .seconds(LoginMotion.finaleDuration))
        verifying = true
        endEditing()
        revealCode = false
        Task {
            await access.verify(code: submitted)
            // Verification starts immediately. Network time counts toward the short finale.
            if access.loggedIn && !reduceMotion {
                if needsFinale { try? await ContinuousClock().sleep(until: deadline) }
                if access.loggedIn {
                    celebrating = true
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            if !access.loggedIn {
                celebrating = false
                code = ""
            }
            verifying = false
        }
    }

    private var greetingText: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return "上午好"
        case 12..<18: return "下午好"
        default: return "晚上好"
        }
    }

    private var loginCard: some View {
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(greetingText).font(.title2.bold())
                Spacer()
                Text("登录荔枝音乐").font(.subheadline).foregroundStyle(Color.sub)
            }
            VStack(spacing: LoginTheaterView.gap) {
                Color.clear.frame(height: LoginTheaterView.stageHeight)
                    .background(
                        LinearGradient(colors: [.softBrand, .white], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 16)
                    )
                field(.email) {
                    TextField("邮箱", text: $access.email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.emailAddress)
                        .focused($emailFocused)
                }
                field(.code) {
                    LoginCodeField(text: $code, editing: $codeFocused, revealed: revealCode)
                }
                    .overlay(alignment: .trailing) {
                        Button(revealCode ? "隐藏" : "显示") {
                            revealCode.toggle()
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.brand)
                        .frame(width: 54, height: 46)
                        .accessibilityLabel(revealCode ? "隐藏验证码" : "显示验证码")
                    }
            }
            .overlay { LoginTheaterView(mode: theaterMode) }
            .onChange(of: code) { _, value in
                if value.count == 6 && hasChallenge { submitCode() }
            }
            .onChange(of: access.email) { old, new in
                if Access.normalizedEmail(old) != Access.normalizedEmail(new) {
                    code = ""
                    revealCode = false
                    access.message = ""
                }
            }
            HStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    let remaining = hasChallenge ? max(0, Int(ceil(resendAfter.timeIntervalSince(clock.date)))) : 0
                    Button(action: requestCode) {
                        Text(sending ? "发送中…" : remaining > 0 ? "重新发送 (\(remaining)s)" : "发送验证码")
                            .foregroundStyle(remaining > 0 ? Color.sub : Color.brand)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity).frame(height: 48)
                            .background(Color.softBrand, in: .capsule)
                    }
                    .disabled(remaining > 0)
                }
                Button(action: submitCode) {
                    Text(verifying ? "登录中…" : "登录").foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 48)
                        .background(Color.brand, in: .capsule)
                }
                .disabled(code.count != 6)
            }
            .font(.subheadline.weight(.semibold))
            if !access.message.isEmpty && !verifying {
                Text(access.message).font(.caption).foregroundStyle(Color.sub)
            }
        }
        .padding(18)
        .background(Color.white, in: .rect(cornerRadius: 18))
    }

    private func field<Content: View>(_ kind: LoginTheaterFocus, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.leading, 16).padding(.trailing, 54)
            .frame(height: LoginTheaterView.fieldHeight)
            .background(Color.page, in: .rect(cornerRadius: 14))
            .overlay {
                let active = loginFocus == kind
                RoundedRectangle(cornerRadius: 14)
                    .stroke(active ? Color.brand.opacity(0.65) : Color.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

/// Keep a single first responder when the user toggles visibility.
private struct LoginCodeField: UIViewRepresentable {
    @Binding var text: String
    @Binding var editing: Bool
    let revealed: Bool
    @Environment(\.isEnabled) private var enabled

    init(text: Binding<String>, editing: Binding<Bool>, revealed: Bool) {
        _text = text
        _editing = editing
        self.revealed = revealed
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var source: LoginCodeField
        init(_ source: LoginCodeField) { self.source = source }

        func textFieldDidBeginEditing(_ field: UITextField) { if !source.editing { source.editing = true } }
        func textFieldDidEndEditing(_ field: UITextField) { if source.editing { source.editing = false } }
        // A complete code from Paste or AutoFill replaces any partial entry.
        func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange,
                       replacementString input: String) -> Bool {
            if input.isEmpty { return true }
            let digits = input.filter { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, digits.count <= 6,
                  input.allSatisfy({ ($0.isASCII && $0.isNumber) || $0.isWhitespace || $0 == "-" })
            else { return false }
            if digits.count == 6 {
                field.text = digits
                field.sendActions(for: .editingChanged)
                return false
            }
            return digits == input && (field.text ?? "").utf16.count - range.length + digits.count <= 6
        }

        @objc func changed(_ field: UITextField) {
            let value = field.text ?? ""
            guard value.count <= 6, value.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                field.text = source.text
                return
            }
            source.text = value
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.keyboardType = .numberPad
        field.textContentType = .oneTimeCode
        field.placeholder = "6 位验证码"
        field.accessibilityLabel = "6 位验证码"
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.source = self
        field.isEnabled = enabled
        if !editing && field.isFirstResponder { field.resignFirstResponder() }
        if enabled && editing && !field.isFirstResponder && field.window != nil {
            field.becomeFirstResponder()
        }
        if field.isSecureTextEntry == revealed {
            let selection = field.selectedTextRange
            field.isSecureTextEntry = !revealed
            field.text = text
            field.selectedTextRange = selection
        } else if field.text != text {
            field.text = text
        }
    }
}

struct RootView: View {
    @ObservedObject var access: Access
    @StateObject private var player: Player
    @StateObject private var favorites = Favorites()
    @State private var albums: [Album] = []
    @State private var query = ""
    @State private var showPlayer = false
    @State private var playerTab = 0
    @State private var showLogin = false

    init(access: Access) {
        self.access = access
        _player = StateObject(wrappedValue: Player(access: access))
    }

    private var shownAlbums: [Album] {
        query.isEmpty ? albums : albums.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.tracks.contains { $0.title.localizedCaseInsensitiveContains(query) }
        }
    }
    private var favoriteTracks: [Track] {
        let byID = Dictionary(uniqueKeysWithValues: albums.flatMap(\.tracks).map { ($0.id, $0) })
        return favorites.ids.compactMap { byID[$0] }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Color.page.ignoresSafeArea()
                VStack(spacing: 0) {
                    header
                    searchField
                    albumGrid
                }
                VStack(spacing: 8) {
                    if let track = player.current { playerPill(track) }
                    tabBar
                }
                .padding(.horizontal, 14).padding(.bottom, 10)
            }
            .navigationBarHidden(true)
            .navigationDestination(for: Album.self) { album in
                AlbumView(album: album, player: player, favorites: favorites, access: access) { page in
                    playerTab = page; showPlayer = true
                }
            }
        }
        .sheet(isPresented: $showPlayer) {
            PlayerView(player: player, favorites: favorites, access: access, tab: $playerTab)
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showLogin) {
            LoginView(access: access, favorites: favorites, player: player,
                      albumCount: albums.count,
                      trackCount: albums.reduce(0) { $0 + $1.tracks.count },
                      allTracks: albums.flatMap(\.tracks)) { page in
                // 个人中心是 sheet，先关掉它再开播放页，不然两个 sheet 会打架。
                playerTab = page; showLogin = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showPlayer = true }
            }
        }
        .task {
            if albums.isEmpty,
               let url = Bundle.main.url(forResource: "catalog", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let tracks = try? JSONDecoder().decode([Track].self, from: data) {
                albums = Catalog.albums(from: tracks)
                LocalLibrary.shared.refresh(tracks: tracks)
            }
        }
    }

    // 顶部：专辑标题 + 搜索 / 歌单 / 我
    private var header: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(greeting).font(.system(size: 28, weight: .bold))
                Text("荔枝音乐 · 李志").font(.system(size: 12)).foregroundStyle(Color.sub)
            }
            Spacer()
            NavigationLink {
                PlaylistView(tracks: favoriteTracks, player: player, favorites: favorites, access: access) { page in
                    playerTab = page; showPlayer = true
                }
            } label: {
                Image(systemName: "heart").font(.title3)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: .circle)
                    .overlay { Circle().strokeBorder(Color.line) }
                    .contentShape(.circle)
            }.accessibilityLabel("我的歌单")
            headerButton(access.loggedIn ? "person.fill" : "person",
                         "个人中心") { showLogin = true }
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 16)
        .frame(height: 62)
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<11: return "早上好"
        case 11..<14: return "中午好"
        case 14..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    private func headerButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3)
                .frame(width: 44, height: 44).contentShape(.rect)
        }.accessibilityLabel(label)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.sub)
            TextField("搜索专辑或歌曲", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(Color.sub)
            }
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 14).frame(height: 40)
        .background(Color.white, in: .capsule)
        .overlay { Capsule().strokeBorder(Color.line) }
        .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
        .padding(.horizontal, 14).padding(.bottom, 10)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // 首页：渐变大卡片 + 横滑推荐专辑 + 全部专辑三列
    private var allTracks: [Track] { albums.flatMap(\.tracks) }
    private var dailyTrack: Track? {
        guard !allTracks.isEmpty else { return nil }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        return allTracks[day % allTracks.count]
    }

    private func heroCard(_ card: FeatureCardModel, subtitle: String? = nil,
                          action: @escaping () -> Void) -> some View {
        let size = FeatureCardModel.size
        let colors = card.gradient.map { Color(red: Double($0.r), green: Double($0.g), blue: Double($0.b)) }
        return Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                if let url = card.coverURL {
                    CoverImage(url: url).opacity(0.65)
                }
                LinearGradient(colors: [.black.opacity(0.08), .black.opacity(0.64)],
                               startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: card.showsDate ? "\(Calendar.current.component(.day, from: Date())).square.fill" : card.symbol)
                        .font(.system(size: 27, weight: .medium))
                    Spacer()
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(card.title).font(.headline)
                            Text(subtitle ?? card.subtitle).font(.caption).opacity(0.88).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "play.fill").font(.footnote.bold())
                            .frame(width: 32, height: 32).background(.white.opacity(0.24), in: .circle)
                    }
                }.padding(14)
            }
            .foregroundStyle(.white)
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: 16))
        }.buttonStyle(.plain)
    }

    private var heroRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                heroCard(.init(kind: .daily, coverURL: dailyTrack?.coverURL),
                         subtitle: dailyTrack?.title) {
                    guard let track = dailyTrack, let i = allTracks.firstIndex(of: track) else { return }
                    player.play(queue: allTracks, index: i)
                    playerTab = 0
                    showPlayer = true
                }
                heroCard(.init(kind: .fm, coverURL: nil)) {
                    guard !allTracks.isEmpty else { return }
                    player.play(queue: allTracks.shuffled(), index: 0)
                    playerTab = 0
                    showPlayer = true
                }
                heroCard(.init(kind: .heartbeat, coverURL: favoriteTracks.first?.coverURL),
                         subtitle: favoriteTracks.isEmpty ? "先点红心收藏歌曲" : nil) {
                    player.play(queue: favoriteTracks.shuffled(), index: 0)
                    playerTab = 0
                    showPlayer = true
                }.disabled(favoriteTracks.isEmpty)
            }.scrollTargetLayout()
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
    }

    private func sectionTitle(_ title: String, _ sub: String = "") -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 20, weight: .bold))
            if !sub.isEmpty {
                Text(sub).font(.system(size: 13)).foregroundStyle(Color.sub)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    private var recommendRow: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(Array(albums.prefix(12))) { album in
                    NavigationLink(value: album) {
                        VStack(alignment: .leading, spacing: 7) {
                            CoverImage(url: album.coverURL, pixels: 480)
                                .frame(width: 148, height: 148)
                                .clipShape(.rect(cornerRadius: 12))
                            Text(album.name).font(.system(size: 15, weight: .medium)).lineLimit(1)
                            Text("李志 · \(album.tracks.count) 首")
                                .font(.system(size: 13)).foregroundStyle(Color.sub)
                        }
                        .foregroundStyle(Color.ink).frame(width: 148, alignment: .leading)
                        .contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    private var albumGrid: some View {
        ScrollView {
            VStack(spacing: 20) {
                if query.isEmpty && !albums.isEmpty {
                    heroRow
                    VStack(spacing: 12) { sectionTitle("每日推荐", "根据日期为你选"); dailyList }
                    VStack(spacing: 12) { sectionTitle("推荐专辑", "李志"); recommendRow }
                    sectionTitle("全部专辑", "\(albums.count) 张")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3),
                          spacing: 22) {
                    ForEach(shownAlbums) { album in
                        NavigationLink(value: album) {
                            VStack(alignment: .leading, spacing: 6) {
                                CoverImage(url: album.coverURL, pixels: 420)
                                    .aspectRatio(1, contentMode: .fit)
                                    .clipShape(.rect(cornerRadius: 12))
                                Text(album.name)
                                    .font(.system(size: 15, weight: .medium)).lineLimit(1)
                                Text("李志").font(.system(size: 13)).foregroundStyle(Color.sub)
                            }
                            .foregroundStyle(Color.ink)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                if shownAlbums.isEmpty && !albums.isEmpty {
                    Text("没找到").foregroundStyle(Color.sub).padding(.top, 40)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, player.current == nil ? 92 : 176)
        }
        .scrollIndicators(.hidden)
    }

    private var dailyTracks: [Track] {
        guard !allTracks.isEmpty else { return [] }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        let start = (day * 6) % allTracks.count
        return (0..<min(6, allTracks.count)).map { allTracks[(start + $0) % allTracks.count] }
    }

    private var dailyList: some View {
        VStack(spacing: 0) {
            ForEach(Array(dailyTracks.enumerated()), id: \.element.id) { offset, track in
              HStack(spacing: 0) {
                Button {
                    if let i = allTracks.firstIndex(of: track) {
                        player.play(queue: allTracks, index: i); playerTab = 0; showPlayer = true
                    }
                } label: {
                    HStack(spacing: 12) {
                        CoverImage(url: track.coverURL, pixels: 160)
                            .frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(.system(size: 16, weight: .medium)).lineLimit(1)
                            Text("李志 - \(track.album)").font(.system(size: 13))
                                .foregroundStyle(Color.sub).lineLimit(1)
                        }
                        Spacer()
                        if player.current?.id == track.id {
                            Image(systemName: player.playing ? "waveform" : "pause.circle.fill")
                                .font(.system(size: 20)).foregroundStyle(Color.brand)
                        }
                    }
                    .foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.leading, 14).padding(.vertical, 9)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Button { favorites.toggle(track) } label: {
                    Image(systemName: favorites.contains(track) ? "heart.fill" : "heart")
                        .font(.system(size: 17))
                        .foregroundStyle(favorites.contains(track) ? Color.brand : Color.sub)
                        .frame(width: 44, height: 52).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(favorites.contains(track) ? "取消收藏" : "收藏")
              }
                if offset < dailyTracks.count - 1 {
                    Divider().overlay(Color.line).padding(.leading, 78)
                }
            }
        }
        .background(Color.card, in: .rect(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.line) }
        .padding(.horizontal, 16)
    }

    // Kumone 侧边栏在 iPhone 上收成悬浮玻璃底栏，入口还是原来的页面。
    private var tabBar: some View {
        HStack(spacing: 0) {
            tabItem("house.fill", "首页", selected: true) {}
            NavigationLink {
                PlaylistView(tracks: favoriteTracks, player: player, favorites: favorites, access: access) { page in
                    playerTab = page; showPlayer = true
                }
            } label: { tabLabel("heart", "歌单", selected: false) }
                .buttonStyle(.plain)
            NavigationLink {
                LocalSongsView(player: player, favorites: favorites, access: access,
                               allTracks: allTracks) { page in
                    playerTab = page; showPlayer = true
                }
            } label: { tabLabel("arrow.down.circle", "本地", selected: false) }
                .buttonStyle(.plain)
            tabItem(access.loggedIn ? "person.fill" : "person", "我的", selected: false) {
                showLogin = true
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: .capsule)
        .overlay { Capsule().strokeBorder(.white.opacity(0.55)) }
        .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
    }

    private func tabItem(_ icon: String, _ title: String, selected: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) { tabLabel(icon, title, selected: selected) }
            .buttonStyle(.plain)
    }

    private func tabLabel(_ icon: String, _ title: String, selected: Bool) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.system(size: 19, weight: .semibold))
            Text(title).font(.system(size: 11, weight: selected ? .semibold : .regular))
        }
        .foregroundStyle(selected ? Color.brand : Color.sub)
        .frame(maxWidth: .infinity).frame(height: 48)
        .background(selected ? Color.softBrand : Color.clear, in: .capsule)
        .contentShape(.capsule)
    }

    // 悬浮玻璃播放条：方封面 + 歌名 / 李志 - 专辑 + 控制键 + 红色进度线
    private func playerPill(_ track: Track) -> some View {
        PillView(track: track, player: player, favorites: favorites) {
            playerTab = 0; showPlayer = true
        } openQueue: {
            playerTab = 1; showPlayer = true
        }
    }
}

private struct PillView: View {
    let track: Track
    @ObservedObject var player: Player
    @ObservedObject var favorites: Favorites
    let openPlayer: () -> Void
    let openQueue: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: openPlayer) {
                HStack(spacing: 10) {
                    CoverImage(url: track.coverURL, pixels: 240)
                        .frame(width: 38, height: 38).clipShape(.rect(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.subheadline.weight(.semibold))
                        Text("李志 · \(track.album)").font(.caption).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }.contentShape(.rect)
            }.accessibilityHint("打开正在播放")
            transport("backward.fill", "上一首") { player.previous() }
            transport(player.playing ? "pause.fill" : "play.fill", player.playing ? "暂停" : "播放") { player.toggle() }
            transport("forward.fill", "下一首") { player.next() }
        }
        .buttonStyle(.plain)
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 4)
        .background(.regularMaterial, in: .capsule)
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { value in
            if value.translation.height < -28 && -value.translation.height > abs(value.translation.width) {
                openPlayer()
            }
        })
        .contextMenu {
            Button(favorites.contains(track) ? "取消收藏" : "收藏") { favorites.toggle(track) }
            Button("播放队列", action: openQueue)
        }
    }

    private func transport(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .bold))
                .frame(width: 44, height: 44).contentShape(.rect)
        }.accessibilityLabel(label)
    }
}

/// 开通套餐档位：天数 0 = 永久，价格服务器下发（分）。
struct PayPlan: Identifiable, Equatable {
    let days: Int
    let priceCents: Int
    var id: Int { days }
    var title: String { days == 0 ? "永久" : "\(days) 天" }
    var priceText: String { "¥" + String(format: "%.2f", Double(priceCents) / 100) }
}

/// 歌曲下载：填邮箱下单，扫小号微信赞赏码付固定价、备注填邮箱，服务器监听
/// 到账后自动开通并把开通码发到邮箱；开通码输入兜底。
/// 已开通直接下载服务器原文件到 App 内，可再分享保存到「文件」。
private struct DownloadView: View {
    let track: Track
    @ObservedObject var access: Access
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var email = ""
    @State private var code = ""
    /// 只锁正在做的那件短操作（下单/检查/开通/下载）。
    /// 下单后的到账轮询不占 busy，不然 10 分钟里检查、开通码按钮全点不了，
    /// 首次进付费页下完单就像卡住了一样。
    private enum BusyAction { case none, order, check, redeem, download }
    @State private var busyAction: BusyAction = .none
    private var busy: Bool { busyAction != .none }
    /// 后台到账轮询是否在跑（不锁界面）
    @State private var polling = false
    @State private var message = ""
    @State private var downloadedURL: URL?
    /// 赞赏订单实际要付的金额（分），下单后显示赞赏码
    @State private var payAmountCents: Int?
    /// 选中的开通天数，nil = 还没选（用服务器基准档）
    @State private var selectedDays: Int?
    private var selectedPlan: PayPlan? {
        access.payPlans.first { $0.days == selectedDays }
            ?? access.payPlans.first { $0.days == access.payDays }
            ?? access.payPlans.first
    }
    private let donateURL = URL(string: "https://xn--1lqq7iexp1vp.com/donate/")!

    private var expiryText: String {
        guard let ts = access.downloadExpiresAt else { return "永久" }
        return "到期 " + Date(timeIntervalSince1970: ts)
            .formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        ScrollView {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 44)).foregroundStyle(Color.brand)
            if access.downloadActive || downloadedURL != nil {
                Text(access.downloadActive ? "下载已开通" : "已下载到本地").font(.title3.bold())
                if access.downloadActive {
                    Text("\(access.downloadEmail) · \(expiryText)")
                        .font(.subheadline).foregroundStyle(Color.sub)
                }
                if let downloadedURL {
                    Text("《\(track.title)》已在本地歌曲里，可离线播放").font(.subheadline)
                    ShareLink(item: downloadedURL) {
                        Label("保存 / 分享文件", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 50)
                            .background(Color.brand, in: .capsule)
                    }
                } else {
                    Button { download() } label: {
                        Label(busyAction == .download ? "下载中…" : "下载《\(track.title)》",
                              systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 50)
                            .background(Color.brand, in: .capsule)
                    }.disabled(busy)
                }
            } else {
                Text("歌曲下载为付费功能").font(.title3.bold())
                Text(access.loggedIn
                     ? "《\(track.title)》下载需付费开通。\n开通绑当前登录邮箱 \(access.email)，付款后自动开通。"
                     : "《\(track.title)》下载需付费开通。\n请先登录，开通绑登录邮箱。")
                    .font(.subheadline).foregroundStyle(Color.sub)
                    .multilineTextAlignment(.center)
                TextField("邮箱", text: $email)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.emailAddress)
                    .padding(.horizontal, 14).frame(height: 48)
                    .background(Color.white, in: .rect(cornerRadius: 12))
                TextField("开通码，如 LZ-XXXX-XXXX-XXXX", text: $code)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .padding(.horizontal, 14).frame(height: 48)
                    .background(Color.white, in: .rect(cornerRadius: 12))
                if payAmountCents == nil, access.payPlans.count > 1,
                   access.paywatchEnabled || access.payEnabled {
                    HStack(spacing: 8) {
                        ForEach(access.payPlans) { plan in
                            Button { selectedDays = plan.days } label: {
                                VStack(spacing: 2) {
                                    Text(plan.title).font(.subheadline.weight(.semibold))
                                    Text(plan.priceText).font(.caption)
                                }
                                .foregroundStyle(selectedPlan?.days == plan.days ? .white : Color.brand)
                                .frame(maxWidth: .infinity).frame(height: 52)
                                .background(selectedPlan?.days == plan.days ? Color.brand : Color.white,
                                            in: .rect(cornerRadius: 12))
                            }
                        }
                    }
                }
                if access.paywatchEnabled {
                    if let payAmountCents {
                        if let qr = PayQRCode.image {
                            Image(uiImage: qr)
                                .resizable().scaledToFit()
                                .frame(width: 230)
                                .background(Color.white, in: .rect(cornerRadius: 16))
                                .accessibilityLabel("微信赞赏码")
                        }
                        Text("请付 ¥\(String(format: "%.2f", Double(payAmountCents) / 100))")
                            .font(.title2.bold()).foregroundStyle(Color.brand)
                        Text("付款备注/留言必须填你的邮箱：\(email)\n不填或填错无法自动开通。保存图片到微信扫一扫付款，30 分钟内有效。到账后自动开通，开通码发到你的邮箱。")
                            .font(.caption).foregroundStyle(Color.sub)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 12) {
                            if let qr = PayQRCode.image {
                                ShareLink(item: Image(uiImage: qr),
                                          preview: SharePreview("微信赞赏码", image: Image(uiImage: qr))) {
                                    Label("保存赞赏码", systemImage: "square.and.arrow.down")
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                        .frame(maxWidth: .infinity).frame(height: 46)
                                        .background(Color.brand, in: .capsule)
                                }
                            }
                            Button { openURL(URL(string: "weixin://")!) } label: {
                                Label("打开微信", systemImage: "message.fill")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.brand)
                                    .frame(maxWidth: .infinity).frame(height: 46)
                                    .background(Color.white, in: .capsule)
                            }
                        }
                        Button { UIPasteboard.general.string = email; message = "邮箱已复制，付款备注粘贴它" } label: {
                            Label("复制邮箱（填付款备注）", systemImage: "doc.on.doc")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Color.brand)
                        }
                        Button { checkPaid() } label: {
                            Text(busyAction == .check ? "检查中…" : "已付款，检查开通").font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.brand)
                        }.disabled(busy)
                    } else {
                        Button { paywatch() } label: {
                            Label(busyAction == .order ? "下单中…" : "微信赞赏 \(selectedPlan?.priceText ?? "") 开通 \(selectedPlan?.title ?? "")",
                                  systemImage: "heart.fill")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).frame(height: 50)
                                .background(Color.brand, in: .capsule)
                        }.disabled(busy || email.isEmpty)
                    }
                }
                if access.payEnabled {
                    Button { pay() } label: {
                        Label(busyAction == .order ? "处理中…" : "微信 / 支付宝支付 \(selectedPlan?.priceText ?? "") 开通 \(selectedPlan?.title ?? "")",
                              systemImage: "creditcard.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 50)
                            .background(Color.brand, in: .capsule)
                    }.disabled(busy || email.isEmpty)
                    Button { checkPaid() } label: {
                        Text(busyAction == .check ? "检查中…" : "已付款，检查开通").font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.brand)
                    }.disabled(busy)
                }
                Button { redeem() } label: {
                    Text(busyAction == .redeem ? "开通中…" : "输入开通码开通")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(Color.brand, in: .capsule)
                }.disabled(busy || email.isEmpty || code.isEmpty)
                Button { openURL(donateURL) } label: {
                    Label("去赞赏页", systemImage: "heart.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.brand)
                }.accessibilityLabel("跳转赞赏页")
            }
            if !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(Color.brand)
                    .multilineTextAlignment(.center)
            }
            Button("取消") { dismiss() }
                .font(.subheadline).foregroundStyle(Color.sub)
        }
        .foregroundStyle(Color.ink)
        .padding(24)
        .background(Color.card, in: .rect(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Color.line) }
        .padding(14)
        }
        .background(Color.page)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task {
            if email.isEmpty {
                email = access.email
            }
            if downloadedURL == nil { downloadedURL = LocalLibrary.localURL(for: track) }
            // 两个刷新并行，首次进页面别串行等，免得付费按钮半天不出来像卡住
            async let status: Void = access.refreshDownloadStatus()
            async let config: Void = access.refreshPayConfig()
            _ = await (status, config)
            if !access.downloadActive { await access.pollPayStatus() }
        }
    }

    /// 到账轮询放后台跑，不锁界面：轮询期间保存赞赏码、打开微信、
    /// 复制邮箱、检查开通、输开通码都能点。重复下单不叠加轮询。
    private func startPolling(times: Int) {
        guard !polling else { return }
        polling = true
        Task {
            for _ in 0..<times {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if access.downloadActive { break }
                if await access.pollPayStatus() { message = ""; break }
            }
            polling = false
        }
    }

    private func pay() {
        guard !busy else { return }
        busyAction = .order; message = ""
        Task {
            do {
                let url = try await access.createPayOrder(email: email, days: selectedPlan?.days)
                openURL(url)
                message = "已打开支付页，付款后回到这里会自动开通"
                busyAction = .none
                startPolling(times: 60)
            } catch {
                message = error.localizedDescription
                busyAction = .none
            }
        }
    }

    private func paywatch() {
        guard !busy else { return }
        busyAction = .order; message = ""
        Task {
            do {
                payAmountCents = try await access.createPaywatchOrder(email: email, days: selectedPlan?.days)
                message = "订单已生成，扫码付上面的金额"
                busyAction = .none
                startPolling(times: 120)
            } catch {
                message = error.localizedDescription
                busyAction = .none
            }
        }
    }

    private func checkPaid() {
        guard !busy else { return }
        busyAction = .check; message = ""
        Task {
            if await access.pollPayStatus() { message = "" }
            else { message = "还没查到付款，刚付完等几秒再点" }
            busyAction = .none
        }
    }

    private func redeem() {
        guard !busy else { return }
        busyAction = .redeem; message = ""
        Task {
            do {
                try await access.redeemDownload(email: email, code: code)
                message = ""
            } catch { message = error.localizedDescription }
            busyAction = .none
        }
    }

    private func download() {
        guard !busy else { return }
        busyAction = .download; message = ""
        Task {
            do { downloadedURL = try await access.downloadTrack(track) }
            catch { message = error.localizedDescription }
            busyAction = .none
        }
    }
}

/// 曲目行：序号 + 歌名 + 红心 + 实测音质徽标 + 李志 - 专辑，照歌单截图排。
private struct TrackRow: View {
    let number: Int
    let track: Track
    @ObservedObject var player: Player
    @ObservedObject var favorites: Favorites
    @ObservedObject var access: Access
    let play: () -> Void
    @ObservedObject private var local = LocalLibrary.shared
    @State private var showDownload = false

    var body: some View {
        HStack(spacing: 14) {
            Text("\(number)")
                .font(.system(size: 15)).monospacedDigit()
                .foregroundStyle(player.current?.id == track.id ? Color.brand : Color.sub)
                .frame(width: 24)
            Button(action: play) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).font(.system(size: 17)).lineLimit(1)
                    HStack(spacing: 6) {
                        if favorites.contains(track) {
                            Image(systemName: "heart.fill").font(.system(size: 11))
                                .foregroundStyle(Color.brand)
                        }
                        if let quality = track.qualityBadgeLabel {
                            Text(quality).font(.system(size: 11))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .overlay { Capsule().strokeBorder(Color.sub.opacity(0.6)) }
                                .foregroundStyle(Color.sub)
                        }
                        Text("李志 - \(track.album)").font(.system(size: 13))
                            .foregroundStyle(Color.sub).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button { showDownload = true } label: {
                Image(systemName: local.contains(track)
                      ? "checkmark.circle.fill" : "arrow.down.circle")
                    .font(.system(size: 17))
                    .foregroundStyle(local.contains(track) ? Color.brand : Color.sub)
                    .frame(width: 38, height: 42).contentShape(.circle)
            }
            .accessibilityLabel(local.contains(track) ? "已下载到本地" : "下载歌曲，付费功能")
            Button { favorites.toggle(track) } label: {
                Image(systemName: favorites.contains(track) ? "heart.fill" : "heart")
                    .font(.system(size: 17))
                    .foregroundStyle(favorites.contains(track) ? Color.brand : Color.sub)
                    .frame(width: 42, height: 42).contentShape(.circle)
            }
            .accessibilityLabel(favorites.contains(track) ? "取消收藏" : "收藏")
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color.card)
        .overlay(alignment: .bottom) {
            Divider().overlay(Color.line).padding(.leading, 54)
        }
        .sheet(isPresented: $showDownload) { DownloadView(track: track, access: access) }
    }
}

struct AlbumView: View {
    let album: Album
    @ObservedObject var player: Player
    @ObservedObject var favorites: Favorites
    @ObservedObject var access: Access
    let openPlayer: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.page.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        CoverImage(url: album.coverURL, pixels: 480)
                            .frame(width: 132, height: 132)
                            .clipShape(.rect(cornerRadius: 14))
                        .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(album.name).font(.system(size: 21, weight: .semibold)).lineLimit(2)
                            Text("李志 · \(album.tracks.count) 首" + (album.qualitySummary.map { " · \($0)" } ?? ""))
                                .font(.system(size: 13)).foregroundStyle(Color.sub)
                            Spacer(minLength: 0)
                            HStack(spacing: 10) {
                                Button {
                                    player.play(queue: album.tracks, index: 0); openPlayer(0)
                                } label: {
                                    Label("全部播放", systemImage: "play.fill")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 18).frame(height: 40)
                                        .background(Color.brand, in: .capsule)
                                }
                                Button {
                                    player.play(queue: album.tracks.shuffled(), index: 0); openPlayer(0)
                                } label: {
                                    Image(systemName: "shuffle")
                                        .frame(width: 40, height: 40)
                                        .background(Color.white, in: .circle)
                                }.accessibilityLabel("随机播放")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(Color.ink)
                    .padding(16)
                    .background(Color.card, in: .rect(cornerRadius: 20))
                    .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Color.line) }
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)

                    LazyVStack(spacing: 0) {
                        ForEach(Array(album.tracks.enumerated()), id: \.element.id) { offset, track in
                            TrackRow(number: offset + 1, track: track,
                                     player: player, favorites: favorites, access: access) {
                                player.play(queue: album.tracks, index: offset); openPlayer(0)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .clipShape(.rect(cornerRadius: 18))
                    .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.line) }
                    .padding(.bottom, player.current == nil ? 20 : 104)
                }
            }
            .scrollIndicators(.hidden)
            if let track = player.current {
                PillView(track: track, player: player, favorites: favorites, openPlayer: { openPlayer(0) }, openQueue: { openPlayer(1) })
                    .padding(.horizontal, 14).padding(.bottom, 10)
            }
        }
        .navigationTitle("专辑")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.page, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold))
                }.accessibilityLabel("返回")
            }
        }
    }
}

/// 我的歌单：收藏的歌，照截图排——大标题、全部播放、编号曲目、底部胶囊。
struct PlaylistView: View {
    let tracks: [Track]
    @ObservedObject var player: Player
    @ObservedObject var favorites: Favorites
    @ObservedObject var access: Access
    let openPlayer: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.page.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        CoverImage(url: tracks.first?.coverURL, pixels: 480)
                            .frame(width: 132, height: 132)
                            .clipShape(.rect(cornerRadius: 10))
                            .overlay {
                                if tracks.isEmpty {
                                    Image(systemName: "heart.fill").font(.title)
                                        .foregroundStyle(Color.brand)
                                }
                            }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("我的歌单").font(.system(size: 23, weight: .semibold))
                            Text(tracks.isEmpty ? "还没有收藏" : "收藏了 \(tracks.count) 首")
                                .font(.system(size: 13)).foregroundStyle(Color.sub)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(Color.ink)
                    .padding(16)
                    .background(Color.card, in: .rect(cornerRadius: 20))
                    .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Color.line) }
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)

                    if tracks.isEmpty {
                        Text("在专辑或播放页点红心，喜欢的歌会出现在这里")
                            .font(.system(size: 14)).foregroundStyle(Color.sub)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40).padding(.top, 50)
                    } else {
                        Button {
                            player.play(queue: tracks, index: 0); openPlayer(0)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 24)).foregroundStyle(Color.brand)
                                Text("全部播放").font(.system(size: 18, weight: .semibold))
                                Text("(共\(tracks.count)首)").font(.system(size: 14))
                                    .foregroundStyle(Color.sub)
                                Spacer()
                            }
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)

                        LazyVStack(spacing: 0) {
                            ForEach(Array(tracks.enumerated()), id: \.element.id) { offset, track in
                                TrackRow(number: offset + 1, track: track,
                                         player: player, favorites: favorites, access: access) {
                                    player.play(queue: tracks, index: offset); openPlayer(0)
                                }
                            }
                        }
                        Text("—— 到底啦 ——")
                            .font(.system(size: 13)).foregroundStyle(Color.sub)
                            .padding(.vertical, 26)
                    }
                }
                .padding(.bottom, player.current == nil ? 20 : 104)
            }
            .scrollIndicators(.hidden)
            if let track = player.current {
                PillView(track: track, player: player, favorites: favorites, openPlayer: { openPlayer(0) }, openQueue: { openPlayer(1) })
                    .padding(.horizontal, 14).padding(.bottom, 10)
            }
        }
        .navigationTitle("歌单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.page, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold))
                }.accessibilityLabel("返回")
            }
        }
    }
}

/// 播放页：封面取色压暗的沉浸底、大方封面、大字左对齐歌词，
/// 顶部 推荐 / 歌曲 / 歌词，歌曲页是队列。底部控制固定。
private struct ArtworkBackground: UIViewRepresentable, Equatable {
    let colors: ArtworkColors

    func makeUIView(context: Context) -> NowPlayingBackdropView {
        NowPlayingBackdropView(frame: .zero)
    }

    func updateUIView(_ view: NowPlayingBackdropView, context: Context) {
        view.setColors(colors, animated: true)
    }
}

struct PlayerView: View {
    @ObservedObject var player: Player
    @ObservedObject var favorites: Favorites
    @ObservedObject var access: Access
    @Binding var tab: Int
    @Environment(\.dismiss) private var dismiss
    @State private var palette = ArtworkColors.fallback
    @State private var showDownload = false

    private var currentLine: LyricLine? {
        player.lyrics.last(where: { $0.time <= player.time })
    }
    private var nextLines: [LyricLine] {
        guard let current = currentLine,
              let i = player.lyrics.firstIndex(where: { $0.id == current.id })
        else { return [] }
        return Array(player.lyrics.dropFirst(i + 1).prefix(2))
    }

    var body: some View {
        ZStack {
            ArtworkBackground(colors: palette).equatable().ignoresSafeArea()
            VStack(spacing: 14) {
                topTabs
                Group {
                    if tab == 0 { vinylPage }
                    else if tab == 1 { queuePage }
                    else { lyricsPage }
                }
                .frame(maxHeight: .infinity)
                bottomControls
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 18)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showDownload) {
            if let track = player.current { DownloadView(track: track, access: access) }
        }
        .task(id: player.current?.coverURL) {
            guard let url = player.current?.coverURL,
                  let image = await CoverStore.shared.load(url, pixels: 900) else {
                if !Task.isCancelled { palette = .fallback }
                return
            }
            guard !Task.isCancelled else { return }
            palette = ArtworkPalette.extract(from: image, cacheKey: url.absoluteString)
        }
    }

    private var topTabs: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.body.weight(.semibold))
                    .frame(width: 44, height: 44).contentShape(.circle)
            }.accessibilityLabel("收起")
            Spacer()
            ForEach(Array(["播放", "队列", "歌词"].enumerated()), id: \.offset) { index, title in
                Button {
                    withAnimation(.smooth(duration: 0.25)) { tab = index }
                } label: {
                    Text(title)
                        .font(.system(size: 17, weight: tab == index ? .semibold : .regular))
                        .foregroundStyle(tab == index ? Color.white : Color.white.opacity(0.45))
                        .frame(width: 58, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == index ? [.isSelected] : [])
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(.white.opacity(0.10), in: .capsule)
    }

    // 大方封面 + 当前歌词一行
    private var vinylPage: some View {
        GeometryReader { geo in
            let showPreview = currentLine != nil && geo.size.height >= 310
            let side = min(geo.size.width, max(0, geo.size.height - (showPreview ? 156 : 0)))
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if let track = player.current {
                    CoverImage(url: track.coverURL, pixels: 900)
                        .frame(width: side, height: side)
                        .clipShape(.rect(cornerRadius: 18))
                        .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
                        .onTapGesture { player.toggle() }
                        .accessibilityLabel(player.playing ? "暂停" : "播放")
                }
                if showPreview, let line = currentLine {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(line.text).font(.system(size: 21, weight: .bold))
                            .foregroundStyle(.white).lineLimit(2)
                        ForEach(nextLines.prefix(1)) { next in
                            Text(next.text).font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(.ultraThinMaterial, in: .rect(cornerRadius: 18))
                    .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.18)) }
                    .contentShape(.rect)
                    .onTapGesture { withAnimation(.smooth(duration: 0.25)) { tab = 2 } }
                    .padding(.top, 16)
                    .accessibilityLabel("打开歌词面板")
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var lyricsPage: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    ForEach(player.lyrics) { line in
                        let isCurrent = line.id == currentLine?.id
                        Text(line.text)
                            .font(.system(size: isCurrent ? 27 : 21,
                                          weight: isCurrent ? .bold : .semibold))
                            .foregroundStyle(Color.white.opacity(isCurrent ? 1 : 0.42))
                            .multilineTextAlignment(.leading)
                            .animation(.smooth(duration: 0.25), value: isCurrent)
                            // 点任意一句歌词，跳到那句的时间播放；
                            // 整行宽度都可点，不用正好点中文字。
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                            .onTapGesture { player.seekToLyric(line) }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint("跳到这句歌词播放")
                            .id(line.id)
                    }
                    if player.lyrics.isEmpty {
                        Text("暂无歌词").foregroundStyle(Color.white.opacity(0.45)).padding(.top, 60)
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 60)
            }
            .scrollIndicators(.hidden)
            .onChange(of: currentLine?.id) { _, id in
                guard let id else { return }
                withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var queuePage: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(player.queue.enumerated()), id: \.element.id) { offset, track in
                    TrackRow(number: offset + 1, track: track,
                             player: player, favorites: favorites, access: access) {
                        player.play(queue: player.queue, index: offset)
                    }
                }
            }
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
        .background(Color.white, in: .rect(cornerRadius: 18))
        .padding(.horizontal, -8)
    }

    private var bottomControls: some View {
        VStack(spacing: 12) {
            if let track = player.current {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.system(size: 23, weight: .semibold)).lineLimit(1)
                        Text("李志 - \(track.album)" + ([track.qualityLabel, track.qualityDetail,
                                player.isLocal ? "本地" : nil]
                                .compactMap { $0 }.isEmpty ? ""
                                : " · " + [track.qualityLabel, track.qualityDetail,
                                           player.isLocal ? "本地" : nil]
                                    .compactMap { $0 }.joined(separator: " · ")))
                            .font(.system(size: 14))
                            .foregroundStyle(Color.white.opacity(0.6)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button { showDownload = true } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 24))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .frame(width: 46, height: 46).contentShape(.circle)
                    }
                    .accessibilityLabel("下载歌曲，付费功能")
                    Button { favorites.toggle(track) } label: {
                        Image(systemName: favorites.contains(track) ? "heart.fill" : "heart")
                            .font(.system(size: 24))
                            .foregroundStyle(favorites.contains(track) ? Color.brand : Color.white.opacity(0.55))
                            .frame(width: 46, height: 46).contentShape(.circle)
                    }
                    .accessibilityLabel(favorites.contains(track) ? "取消收藏" : "收藏")
                }
            }
            if !player.error.isEmpty {
                Text(player.error).foregroundStyle(Color.brand).font(.caption)
            }
            VStack(spacing: 4) {
                Slider(value: Binding(get: { player.time }, set: { player.seek($0) }),
                       in: 0...max(player.duration, 1))
                    .tint(Color.white)
                HStack {
                    Text(format(player.time)); Spacer(); Text(format(player.duration))
                }
                .font(.system(size: 13)).monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.6))
            }
            HStack {
                controlButton(player.repeatOne ? "repeat.1" : "repeat", "循环",
                              active: player.repeatOne) { player.repeatOne.toggle() }
                Spacer()
                controlButton("backward.fill", "上一首") { player.previous() }
                Spacer()
                Button { player.toggle() } label: {
                    Image(systemName: player.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 27, weight: .bold)).foregroundStyle(Color.ink)
                        .frame(width: 68, height: 68)
                        .background(Color.white, in: .circle)
                        .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
                        .contentShape(.circle)
                }.accessibilityLabel(player.playing ? "暂停" : "播放")
                Spacer()
                controlButton("forward.fill", "下一首") { player.next() }
                Spacer()
                controlButton("list.bullet", "队列") {
                    withAnimation(.smooth(duration: 0.25)) { tab = 1 }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func controlButton(_ icon: String, _ label: String, active: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(active ? Color.brand : Color.white)
                .frame(width: 50, height: 50)
                .background(.white.opacity(0.12), in: .circle)
                .contentShape(.circle)
        }.accessibilityLabel(label)
    }

    private func format(_ value: Double) -> String {
        let total = Int(value)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// 个人中心：账号状态、收藏、下载开通状态（含到期时间）、清理缓存。
struct LoginView: View {
    @ObservedObject var access: Access
    @ObservedObject var favorites: Favorites
    @ObservedObject var player: Player
    var albumCount = 0
    var trackCount = 0
    var allTracks: [Track] = []
    var openPlayer: (Int) -> Void = { _ in }
    @ObservedObject private var local = LocalLibrary.shared
    @State private var cacheBytes: Int64?
    @State private var clearing = false
    @State private var confirmClear = false
    @State private var confirmLogout = false
    @State private var clearMessage = ""
    @Environment(\.dismiss) private var dismiss

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    private var downloadExpiryText: String {
        guard access.downloadActive else { return access.loggedIn ? "当前登录邮箱未开通，微信赞赏后自动开通" : "登录后开通，绑登录邮箱" }
        guard let ts = access.downloadExpiresAt else { return "永久有效" }
        let date = Date(timeIntervalSince1970: ts)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        let days = Int(ceil(date.timeIntervalSinceNow / 86400))
        return days > 0
            ? "到期时间 \(formatter.string(from: date)) · 还剩 \(days) 天"
            : "到期时间 \(formatter.string(from: date))"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.page.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        headerCard
                        statsRow
                        localCard
                        downloadCard
                        if access.loggedIn {
                            accountCard
                        }
                        settingsCard
                        if access.loggedIn {
                            Button(role: .destructive) { confirmLogout = true } label: {
                                Text("退出登录").font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.brand)
                                    .frame(maxWidth: .infinity).frame(height: 50)
                                    .background(Color.white, in: .rect(cornerRadius: 14))
                            }
                            .buttonStyle(.plain)
                        }
                        Text("荔枝音乐 \(versionText)")
                            .font(.caption).foregroundStyle(Color.sub)
                            .padding(.top, 4)
                    }
                    .foregroundStyle(Color.ink)
                    .padding(20)
                }
                .scrollIndicators(.hidden)
            }
            .navigationBarHidden(true)
            .task {
                local.refresh(tracks: allTracks)
                cacheBytes = await Task.detached { CoverStore.diskCacheBytes() }.value
                await access.refreshDownloadStatus()
            }
            .confirmationDialog("清理缓存？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清理缓存", role: .destructive) {
                    clearing = true
                    clearMessage = ""
                    Task {
                        let freed = await Task.detached { CoverStore.shared.clearCache() }.value
                        cacheBytes = await Task.detached { CoverStore.diskCacheBytes() }.value
                        clearing = false
                        clearMessage = freed > 0
                            ? "已清理 \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))，封面下次打开重新加载"
                            : "缓存已清理，封面下次打开重新加载"
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只清封面等缓存，不删收藏、登录和本地歌曲。")
            }
            .confirmationDialog("退出登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) { access.logout() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("退出后听歌需要重新邮箱授权；下载开通绑登录邮箱，换账号不共用。")
            }
        }
        .preferredColorScheme(.light)
    }

    // 头部：图标 + 邮箱 + 登录状态
    private var headerCard: some View {
        HStack(spacing: 16) {
            Image(systemName: "music.note")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Color.brand)
                .frame(width: 68, height: 68)
                .background(Color.white, in: .rect(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 5) {
                Text(access.loggedIn ? "个人中心" : "邮箱授权")
                    .font(.title3.bold()).foregroundStyle(.white)
                Text(access.email.isEmpty ? "还没登录" : access.email)
                    .font(.subheadline).foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                Text(access.loggedIn ? "已登录 · \(access.channelLabel)" : "未登录 · 登录后可听歌")
                    .font(.caption).foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
        }
        .padding(20)
        .background(LinearGradient(colors: [Color.brand, Color(red: 0.72, green: 0.08, blue: 0.2)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 22))
    }

    private var statsRow: some View {
        HStack(spacing: 12) {
            stat(value: "\(favorites.ids.count)", label: "收藏歌曲")
            stat(value: albumCount > 0 ? "\(albumCount)" : "—", label: "专辑")
            stat(value: trackCount > 0 ? "\(trackCount)" : "—", label: "全部歌曲")
        }
    }

    private func stat(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title3.bold())
            Text(label).font(.caption).foregroundStyle(Color.sub)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 16)
        .background(Color.white, in: .rect(cornerRadius: 16))
    }

    // 下载开通状态：已开通 / 未开通 + 到期时间
    private var downloadCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3).foregroundStyle(Color.brand)
                Text("歌曲下载").font(.headline)
                Spacer()
                Text(access.downloadActive ? "已开通" : "未开通")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(access.downloadActive
                        ? Color(red: 0.1, green: 0.55, blue: 0.3) : Color.sub)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(access.downloadActive
                        ? Color(red: 0.88, green: 0.96, blue: 0.9)
                        : Color.page, in: .capsule)
            }
            Text(downloadExpiryText)
                .font(.subheadline).foregroundStyle(Color.sub)
            if access.downloadActive, !access.downloadEmail.isEmpty {
                Text("开通邮箱 \(access.downloadEmail)")
                    .font(.caption).foregroundStyle(Color.sub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color.white, in: .rect(cornerRadius: 18))
    }

    // 本地歌曲：在 App 内下载的歌，离线播放
    private var localCard: some View {
        NavigationLink {
            LocalSongsView(player: player, favorites: favorites, access: access,
                           allTracks: allTracks) { page in
                dismiss(); openPlayer(page)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3).foregroundStyle(Color.brand).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text("本地歌曲").font(.headline)
                    Text(local.songs.isEmpty
                         ? "下载的歌会出现在这里，离线也能听"
                         : "\(local.songs.count) 首 · \(ByteCountFormatter.string(fromByteCount: local.totalBytes, countStyle: .file)) · 离线可听")
                        .font(.subheadline).foregroundStyle(Color.sub)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.sub)
            }
            .padding(18)
            .background(Color.white, in: .rect(cornerRadius: 18))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("本地歌曲")
    }

    private var accountCard: some View {
        VStack(spacing: 0) {
            row(icon: "envelope", title: "邮箱", value: access.email)
            Divider().padding(.leading, 52)
            row(icon: "antenna.radiowaves.left.and.right", title: "播放通道", value: access.channelLabel)
            Divider().padding(.leading, 52)
            row(icon: "checkmark.circle", title: "登录状态", value: "已登录")
        }
        .background(Color.white, in: .rect(cornerRadius: 18))
    }

    private var settingsCard: some View {
        VStack(spacing: 0) {
            Button { confirmClear = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "trash").frame(width: 28)
                    Text("清理缓存").font(.subheadline.weight(.semibold))
                    Spacer()
                    if clearing {
                        ProgressView()
                    } else {
                        Text(cacheBytes.map {
                            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                        } ?? "计算中")
                            .font(.subheadline).foregroundStyle(Color.sub)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.sub)
                }
                .padding(.horizontal, 16).frame(height: 54)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(clearing)
            .accessibilityLabel("清理缓存")
            Divider().padding(.leading, 52)
            NavigationLink {
                PlaybackDiagnosticsView(player: player)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "waveform.path.ecg").frame(width: 28)
                    Text("灵动岛诊断报告").font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.sub)
                }
                .padding(.horizontal, 16).frame(height: 54).contentShape(.rect)
            }.buttonStyle(.plain)
            Divider().padding(.leading, 52)
            NavigationLink {
                OpenSourceLicensesView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "doc.text").frame(width: 28)
                    Text("Open Source Licenses").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("MIT").font(.subheadline).foregroundStyle(Color.sub)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.sub)
                }
                .padding(.horizontal, 16).frame(height: 54)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Source Licenses")
            if !clearMessage.isEmpty {
                Divider().padding(.leading, 52)
                Text(clearMessage).font(.caption).foregroundStyle(Color.sub)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        .background(Color.white, in: .rect(cornerRadius: 18))
    }

    private func row(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 28).foregroundStyle(Color.brand)
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            Text(value).font(.subheadline).foregroundStyle(Color.sub).lineLimit(1)
        }
        .padding(.horizontal, 16).frame(height: 54)
    }


}

/// Open Source Licenses (English): this app is MIT licensed and uses no
/// third-party open-source libraries, only Apple system frameworks.
struct OpenSourceLicensesView: View {
    @Environment(\.dismiss) private var dismiss

    private let licenseText = """
    MIT License

    Copyright (c) 2026 xiaotong123520

    Permission is hereby granted, free of charge, to any person obtaining a copy \
    of this software and associated documentation files (the "Software"), to deal \
    in the Software without restriction, including without limitation the rights \
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell \
    copies of the Software, and to permit persons to whom the Software is \
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all \
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR \
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, \
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE \
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER \
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, \
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE \
    SOFTWARE.
    """

    var body: some View {
        ZStack {
            Color.page.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("TingyuFM").font(.title3.weight(.bold))
                        Text("Copyright (C) 2026 xiaotong123520")
                            .font(.subheadline).foregroundStyle(Color.sub)
                        Link("https://github.com/TongCore/TingyuFM",
                             destination: URL(string: "https://github.com/TongCore/TingyuFM")!)
                            .font(.subheadline)
                    }
                    Text("This program is free software: you can redistribute it and/or "
                         + "modify it under the terms of the MIT License, as published "
                         + "in the LICENSE file of this project.")
                        .font(.subheadline).foregroundStyle(Color.sub)
                    Text("This program is distributed in the hope that it will be useful, "
                         + "but WITHOUT ANY WARRANTY; without even the implied warranty "
                         + "of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. "
                         + "See the MIT License for more details.")
                        .font(.subheadline).foregroundStyle(Color.sub)
                    Text("TingyuCore is part of this project and is covered by the "
                         + "same MIT License.")
                        .font(.subheadline).foregroundStyle(Color.sub)
                    Link("Kumone · LGPL-3.0-only", destination: URL(string: "https://github.com/missuo/kumone")!)
                    Text("Adapted feature cards, artwork palette and playback backdrop from Kumone contributors.")
                    ForEach(["Kumone-LGPL", "Kumone-GPL"], id: \.self) { name in
                        if let url = Bundle.main.url(forResource: name, withExtension: "txt"),
                           let text = try? String(contentsOf: url, encoding: .utf8) {
                            DisclosureGroup(name) { Text(verbatim: text).font(.caption).textSelection(.enabled) }
                        }
                    }
                    Text(licenseText)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(Color.white, in: .rect(cornerRadius: 14))
                }
                .foregroundStyle(Color.ink)
                .padding(20)
            }
            .scrollIndicators(.hidden)
        }
        .navigationTitle("Open Source Licenses")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.page, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold))
                }.accessibilityLabel("Back")
            }
        }
    }
}

/// 本地歌曲：App 内下载的歌都在这，点歌离线播放（不走网络），左滑可删。
struct LocalSongsView: View {
    @ObservedObject var player: Player
    @ObservedObject var favorites: Favorites
    @ObservedObject var access: Access
    var allTracks: [Track] = []
    let openPlayer: (Int) -> Void
    @ObservedObject private var local = LocalLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var pendingDelete: LocalLibrary.Song?

    private var playableTracks: [Track] { local.songs.compactMap(\.track) }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.page.ignoresSafeArea()
            if local.songs.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 44)).foregroundStyle(Color.sub)
                    Text("还没有本地歌曲").font(.headline)
                    Text("在专辑或播放页点下载，下载好的歌会出现在这里，没网也能听")
                        .font(.subheadline).foregroundStyle(Color.sub)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .foregroundStyle(Color.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        Button {
                            player.play(queue: playableTracks, index: 0); openPlayer(0)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 24)).foregroundStyle(Color.brand)
                                Text("全部播放").font(.system(size: 18, weight: .semibold))
                                Text("(共\(playableTracks.count)首 · 离线)")
                                    .font(.system(size: 14)).foregroundStyle(Color.sub)
                                Spacer()
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.page)
                    }
                    Section {
                        ForEach(local.songs) { song in
                            songRow(song)
                                .listRowBackground(Color.white)
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        pendingDelete = song
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    } footer: {
                        Text("共 \(local.songs.count) 首 · 占用 \(ByteCountFormatter.string(fromByteCount: local.totalBytes, countStyle: .file))。本地歌曲离线播放，不走网络；删除只删 App 里的文件。")
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .padding(.bottom, player.current == nil ? 0 : 72)
            }
            if let track = player.current {
                PillView(track: track, player: player, favorites: favorites, openPlayer: { openPlayer(0) }, openQueue: { openPlayer(1) })
                    .padding(.horizontal, 14).padding(.bottom, 10)
            }
        }
        .foregroundStyle(Color.ink)
        .navigationTitle("本地歌曲")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.page, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold))
                }.accessibilityLabel("返回")
            }
        }
        .confirmationDialog("删除本地歌曲？",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除《\(pendingDelete?.title ?? "")》", role: .destructive) {
                if let song = pendingDelete { local.delete(song) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("只删 App 里下载的文件，收藏不受影响。")
        }
        .task { local.refresh(tracks: allTracks) }
    }

    private func songRow(_ song: LocalLibrary.Song) -> some View {
        HStack(spacing: 14) {
            CoverImage(url: song.track?.coverURL, pixels: 160)
                .frame(width: 48, height: 48)
                .clipShape(.rect(cornerRadius: 8))
            Button {
                guard let track = song.track,
                      let index = playableTracks.firstIndex(where: { $0.id == track.id })
                else { return }
                player.play(queue: playableTracks, index: index); openPlayer(0)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.title)
                        .font(.system(size: 17))
                        .foregroundStyle(song.track != nil
                                         && player.current?.id == song.track?.id
                                         ? Color.brand : Color.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let track = song.track, favorites.contains(track) {
                            Image(systemName: "heart.fill").font(.system(size: 11))
                                .foregroundStyle(Color.brand)
                        }
                        if let quality = song.track?.qualityBadgeLabel {
                            Text(quality).font(.system(size: 11))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .overlay { Capsule().strokeBorder(Color.sub.opacity(0.6)) }
                                .foregroundStyle(Color.sub)
                        }
                        Text(song.track.map { "李志 - \($0.album)" } ?? "本地文件")
                            .font(.system(size: 13)).foregroundStyle(Color.sub).lineLimit(1)
                    }
                    Text(ByteCountFormatter.string(fromByteCount: song.bytes, countStyle: .file))
                        .font(.system(size: 12)).foregroundStyle(Color.sub)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if let track = song.track {
                Button { favorites.toggle(track) } label: {
                    Image(systemName: favorites.contains(track) ? "heart.fill" : "heart")
                        .font(.system(size: 17))
                        .foregroundStyle(favorites.contains(track) ? Color.brand : Color.sub)
                        .frame(width: 42, height: 42).contentShape(.circle)
                }
                .accessibilityLabel(favorites.contains(track) ? "取消收藏" : "收藏")
            }
        }
        .padding(.vertical, 4)
    }
}
