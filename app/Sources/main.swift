import AppKit
import Foundation
import Network
import WebKit

// MARK: - Paths & Config

let defaultPort: UInt16 = UInt16(ProcessInfo.processInfo.environment["AGY_PET_PORT"] ?? "47291") ?? 47291

func resolveProjectRoot() -> URL {
    if let envRoot = ProcessInfo.processInfo.environment["AGY_PET_ROOT"] {
        return URL(fileURLWithPath: envRoot, isDirectory: true)
    }
    let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    var dir = execURL.deletingLastPathComponent()
    for _ in 0..<5 {
        let candidate = dir.appendingPathComponent("assets/gemini/actions.json")
        if FileManager.default.fileExists(atPath: candidate.path) {
            return dir
        }
        dir = dir.deletingLastPathComponent()
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
}

let projectRoot = resolveProjectRoot()
let assetsRoot = projectRoot.appendingPathComponent("assets/gemini", isDirectory: true)
let webRoot = projectRoot.appendingPathComponent("app/web", isDirectory: true)

// MARK: - Local HTTP + SSE Server

final class PetHTTPServer {
    private let port: UInt16
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.agy-pet.server")
    private var sseClients: [ObjectIdentifier: NWConnection] = [:]

    init(port: UInt16) {
        self.port = port
    }

    func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let err) = state {
                fputs("Server error: \(err)\n", stderr)
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func broadcastEvent(name: String, jsonString: String) {
        let payload = "event: \(name)\ndata: \(jsonString)\n\n"
        guard let data = payload.data(using: .utf8) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            for (id, conn) in self.sseClients {
                conn.send(content: data, completion: .contentProcessed { [weak self] error in
                    if error != nil {
                        self?.sseClients.removeValue(forKey: id)
                        conn.cancel()
                    }
                })
            }
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        readRequest(conn: conn, buffer: Data())
    }

    private func readRequest(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                _ = error
                conn.cancel()
                return
            }
            var acc = buffer
            if let data { acc.append(data) }

            if let headerEnd = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = acc.subdata(in: 0..<headerEnd.lowerBound)
                let bodyStart = headerEnd.upperBound
                let headerStr = String(data: headerData, encoding: .utf8) ?? ""
                let contentLength = self.parseContentLength(headerStr)
                let currentBodyLen = acc.count - bodyStart
                if currentBodyLen >= contentLength || isComplete {
                    let bodyData = acc.subdata(in: bodyStart..<min(acc.count, bodyStart + contentLength))
                    self.dispatch(conn: conn, headerStr: headerStr, body: bodyData)
                    return
                }
            }
            if isComplete {
                conn.cancel()
                return
            }
            self.readRequest(conn: conn, buffer: acc)
        }
    }

    private func parseContentLength(_ header: String) -> Int {
        for line in header.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                return Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        return 0
    }

    private func dispatch(conn: NWConnection, headerStr: String, body: Data) {
        let firstLine = headerStr.split(separator: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
            return
        }
        let method = String(parts[0])
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?").first.map(String.init) ?? rawTarget

        if method == "GET" && path == "/health" {
            sendResponse(conn: conn, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
            return
        }

        if method == "GET" && path == "/events" {
            let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\nAccess-Control-Allow-Origin: *\r\n\r\n: connected\n\n"
            let id = ObjectIdentifier(conn)
            sseClients[id] = conn
            conn.send(content: Data(headers.utf8), completion: .contentProcessed { [weak self] err in
                if err != nil {
                    self?.sseClients.removeValue(forKey: id)
                    conn.cancel()
                }
            })
            return
        }

        if method == "POST" && path == "/hook" {
            let jsonText = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "{}"
            let safeJSON = jsonText.isEmpty ? "{}" : jsonText
            let singleLine = safeJSON.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            broadcastEvent(name: "hook", jsonString: singleLine)
            sendResponse(conn: conn, status: "200 OK", contentType: "application/json", body: Data("{}".utf8))
            return
        }

        if method == "GET" && (path == "/" || path == "/index.html") {
            let indexURL = webRoot.appendingPathComponent("index.html")
            if let data = try? Data(contentsOf: indexURL) {
                sendResponse(conn: conn, status: "200 OK", contentType: "text/html; charset=utf-8", body: data)
            } else {
                sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data("index.html not found".utf8))
            }
            return
        }

        if method == "GET" && path.hasPrefix("/assets/") {
            let relEncoded = String(path.dropFirst("/assets/".count))
            let relPath = relEncoded.removingPercentEncoding ?? relEncoded
            if relPath.contains("..") {
                sendResponse(conn: conn, status: "403 Forbidden", contentType: "text/plain", body: Data("Forbidden".utf8))
                return
            }
            let fileURL = assetsRoot.appendingPathComponent(relPath)
            if let data = try? Data(contentsOf: fileURL) {
                sendResponse(conn: conn, status: "200 OK", contentType: mimeType(for: fileURL.pathExtension), body: data)
            } else {
                sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
            }
            return
        }

        sendResponse(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
    }

    private func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "json": return "application/json; charset=utf-8"
        case "webp": return "image/webp"
        case "png": return "image/png"
        case "m4a": return "audio/mp4"
        case "html": return "text/html; charset=utf-8"
        case "js": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    private func sendResponse(conn: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\nAccess-Control-Allow-Origin: *\r\n\r\n"
        var full = Data(header.utf8)
        full.append(body)
        conn.send(content: full, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}

// MARK: - Transparent Overlay Window & App Delegate

final class PetWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    private var window: PetWindow!
    private var webView: WKWebView!
    private var statusItem: NSStatusItem!
    private let server = PetHTTPServer(port: defaultPort)
    private var currentScale: CGFloat = 1.0
    private var isRoaming = true
    private var isMuted = false

    // Drag & Physics state
    private var isDragging = false
    private var didDrag = false
    private var dragStartMouse = NSPoint.zero
    private var dragStartOrigin = NSPoint.zero
    private var velocitySamples: [(point: NSPoint, time: TimeInterval)] = []
    private var vx: CGFloat = 0
    private var vy: CGFloat = 0
    private var physicsTimer: Timer?
    private var hitTestTimer: Timer?

    private let baseSize = NSSize(width: 393, height: 300)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        do {
            try server.start()
        } catch {
            fputs("Failed to start HTTP server on port \(defaultPort): \(error)\n", stderr)
            NSApp.terminate(nil)
            return
        }

        setupWindow()
        setupStatusBar()
        setupDragAndPhysicsMonitor()
        startHitTestMonitor()

        if let url = URL(string: "http://127.0.0.1:\(defaultPort)/") {
            webView.load(URLRequest(url: url))
        }
    }

    private func setupWindow() {
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: screenFrame.maxX - baseSize.width - 48,
            y: screenFrame.minY
        )
        let rect = NSRect(origin: origin, size: baseSize)

        window = PetWindow(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = false
        window.ignoresMouseEvents = true

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "petBridge")
        config.mediaTypesRequiringUserActionForPlayback = []

        webView = WKWebView(frame: NSRect(origin: .zero, size: baseSize), configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.autoresizingMask = [.width, .height]

        window.contentView = webView
        window.orderFrontRegardless()
    }

    private func startHitTestMonitor() {
        hitTestTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.updateHitTest()
        }
    }

    private func updateHitTest() {
        if isDragging {
            if window.ignoresMouseEvents { window.ignoresMouseEvents = false }
            return
        }
        let mouse = NSEvent.mouseLocation
        let frame = window.frame
        // Tight hitbox around the character sprite (middle 36% width, bottom 68% height)
        let hitW = frame.width * 0.36
        let hitH = frame.height * 0.68
        let hitRect = NSRect(
            x: frame.midX - hitW / 2,
            y: frame.minY,
            width: hitW,
            height: hitH
        )
        let inside = hitRect.contains(mouse)
        if window.ignoresMouseEvents == inside {
            window.ignoresMouseEvents = !inside
        }
    }

    private func setupDragAndPhysicsMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]) { [weak self] event in
            guard let self, event.window === self.window else { return event }

            switch event.type {
            case .rightMouseDown:
                let menu = self.buildPetMenu()
                NSMenu.popUpContextMenu(menu, with: event, for: self.webView)
                return nil

            case .leftMouseDown:
                self.stopPhysics()
                self.isDragging = true
                self.didDrag = false
                self.dragStartMouse = NSEvent.mouseLocation
                self.dragStartOrigin = self.window.frame.origin
                self.velocitySamples = [(self.dragStartMouse, event.timestamp)]
                return event

            case .leftMouseDragged:
                guard self.isDragging else { return event }
                let cur = NSEvent.mouseLocation
                let dx = cur.x - self.dragStartMouse.x
                let dy = cur.y - self.dragStartMouse.y
                if !self.didDrag && hypot(dx, dy) > 4 {
                    self.didDrag = true
                    self.webView.evaluateJavaScript("window.onNativePhysicsState && window.onNativePhysicsState('drag');", completionHandler: nil)
                }
                if self.didDrag {
                    self.window.setFrameOrigin(NSPoint(x: self.dragStartOrigin.x + dx, y: self.dragStartOrigin.y + dy))
                    self.velocitySamples.append((cur, event.timestamp))
                    let cutoff = event.timestamp - 0.12
                    self.velocitySamples.removeAll { $0.time < cutoff }
                }
                return event

            case .leftMouseUp:
                guard self.isDragging else { return event }
                self.isDragging = false
                if self.didDrag {
                    self.computeReleaseVelocity()
                    self.startPhysics()
                } else {
                    if event.clickCount == 2 {
                        self.openAntigravity()
                        self.webView.evaluateJavaScript("window.onDoubleClickPet && window.onDoubleClickPet();", completionHandler: nil)
                    } else if event.clickCount == 1 {
                        self.webView.evaluateJavaScript("window.onSingleClickPet && window.onSingleClickPet();", completionHandler: nil)
                    }
                }
                return event

            default:
                return event
            }
        }
    }

    private func computeReleaseVelocity() {
        guard let first = velocitySamples.first, let last = velocitySamples.last else {
            vx = 0
            vy = 0
            return
        }
        let dt = last.time - first.time
        guard dt > 0.008 else {
            vx = 0
            vy = 0
            return
        }
        let maxV: CGFloat = 2800
        vx = max(-maxV, min(maxV, (last.point.x - first.point.x) / CGFloat(dt)))
        vy = max(-maxV, min(maxV, (last.point.y - first.point.y) / CGFloat(dt)))
    }

    private func startPhysics() {
        stopPhysics()
        webView.evaluateJavaScript("window.onNativePhysicsState && window.onNativePhysicsState('falling');", completionHandler: nil)
        physicsTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.stepPhysics(dt: 1.0 / 60.0)
        }
    }

    private func stopPhysics() {
        physicsTimer?.invalidate()
        physicsTimer = nil
    }

    private func stepPhysics(dt: CGFloat) {
        guard !isDragging, let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame else {
            stopPhysics()
            return
        }

        let gravity: CGFloat = 1750.0
        vy -= gravity * dt
        vx *= 0.995

        var frame = window.frame
        var nextX = frame.origin.x + vx * dt
        var nextY = frame.origin.y + vy * dt

        let minX = screenFrame.minX
        let maxX = screenFrame.maxX - frame.width
        let minY = screenFrame.minY
        let maxY = screenFrame.maxY - frame.height

        if nextX <= minX {
            nextX = minX
            vx = -vx * 0.82
        } else if nextX >= maxX {
            nextX = maxX
            vx = -vx * 0.82
        }

        if nextY >= maxY {
            nextY = maxY
            vy = -vy * 0.78
        }

        if nextY <= minY {
            nextY = minY
            if abs(vy) > 65 {
                vy = -vy * 0.76
                vx *= 0.94
            } else {
                vy = 0
                vx *= 0.88
            }
        }

        frame.origin = NSPoint(x: nextX, y: nextY)
        window.setFrame(frame, display: true)

        if nextY <= minY + 0.5 && abs(vy) < 12 && abs(vx) < 20 {
            stopPhysics()
            webView.evaluateJavaScript("window.onNativePhysicsState && window.onNativePhysicsState('landed');", completionHandler: nil)
        }
    }

    private func openAntigravity() {
        let appURL = URL(fileURLWithPath: "/Applications/Antigravity.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
        } else if let bundleURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity") {
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: config, completionHandler: nil)
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let img = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "AgyPet") {
            img.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "🐾"
        }
        statusItem.menu = buildPetMenu()
    }

    private func buildPetMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Gemini Antigravity Pet", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Antigravity", action: #selector(menuOpenAntigravity), keyEquivalent: "o"))
        menu.addItem(.separator())

        let roamItem = NSMenuItem(title: "Autonomous Wandering", action: #selector(toggleRoaming(_:)), keyEquivalent: "")
        roamItem.state = isRoaming ? .on : .off
        menu.addItem(roamItem)

        let muteItem = NSMenuItem(title: "Mute Audio", action: #selector(toggleMute(_:)), keyEquivalent: "m")
        muteItem.state = isMuted ? .on : .off
        menu.addItem(muteItem)

        let scaleMenu = NSMenu()
        for (label, factor) in [("Small (0.75x)", 0.75), ("Medium (1.0x)", 1.0), ("Large (1.35x)", 1.35)] {
            let item = NSMenuItem(title: label, action: #selector(changeScale(_:)), keyEquivalent: "")
            item.representedObject = NSNumber(value: factor)
            scaleMenu.addItem(item)
        }
        let scaleParent = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        scaleParent.submenu = scaleMenu
        menu.addItem(scaleParent)

        let feedMenu = NSMenu()
        feedMenu.addItem(NSMenuItem(title: "Feed Tokens", action: #selector(feedTokens), keyEquivalent: "f"))
        feedMenu.addItem(NSMenuItem(title: "Feed Random Snack", action: #selector(feedSnack), keyEquivalent: ""))
        let feedParent = NSMenuItem(title: "Feed", action: nil, keyEquivalent: "")
        feedParent.submenu = feedMenu
        menu.addItem(feedParent)

        let actionMenu = NSMenu()
        let categorized = loadCategorizedAnimations()
        if categorized.isEmpty {
            for (title, animId) in [("Idle", "待机呼吸休闲"), ("Write Code", "写代码"), ("Eat Tokens", "吃Token")] {
                let item = NSMenuItem(title: title, action: #selector(triggerAction(_:)), keyEquivalent: "")
                item.representedObject = animId
                actionMenu.addItem(item)
            }
        } else {
            for group in categorized {
                let catMenu = NSMenu()
                for animId in group.items {
                    let displayTitle = animationEnglish[animId] ?? animId
                    let item = NSMenuItem(title: displayTitle, action: #selector(triggerAction(_:)), keyEquivalent: "")
                    item.representedObject = animId
                    catMenu.addItem(item)
                }
                let catTitle = categoryEnglish[group.category] ?? group.category
                let catParent = NSMenuItem(title: "\(catTitle) (\(group.items.count))", action: nil, keyEquivalent: "")
                catParent.submenu = catMenu
                actionMenu.addItem(catParent)
            }
        }
        let actionParent = NSMenuItem(title: "Play Animation", action: nil, keyEquivalent: "")
        actionParent.submenu = actionMenu
        menu.addItem(actionParent)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Drop to Floor", action: #selector(centerPet), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        return menu
    }

    private func loadCategorizedAnimations() -> [(category: String, items: [String])] {
        var seen = Set<String>()
        var order: [String] = []
        var grouped: [String: [String]] = [:]

        for filename in ["manifest.json", "actions.json"] {
            let url = assetsRoot.appendingPathComponent(filename)
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let anims = json["animations"] as? [[String: Any]] else { continue }

            for anim in anims {
                guard let id = anim["id"] as? String, !seen.contains(id) else { continue }
                seen.insert(id)
                let cat = (anim["category"] as? String) ?? "Other"
                if grouped[cat] == nil {
                    order.append(cat)
                    grouped[cat] = []
                }
                grouped[cat]?.append(id)
            }
        }

        return order.map { ($0, grouped[$0] ?? []) }
    }

    @objc private func menuOpenAntigravity() {
        openAntigravity()
    }

    @objc private func toggleRoaming(_ sender: NSMenuItem) {
        isRoaming.toggle()
        statusItem.menu = buildPetMenu()
        webView.evaluateJavaScript("window.setRoaming && window.setRoaming(\(isRoaming));", completionHandler: nil)
    }

    @objc private func toggleMute(_ sender: NSMenuItem) {
        isMuted.toggle()
        statusItem.menu = buildPetMenu()
        webView.evaluateJavaScript("window.setMuted && window.setMuted(\(isMuted));", completionHandler: nil)
    }

    @objc private func changeScale(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        currentScale = CGFloat(num.doubleValue)
        let newSize = NSSize(width: baseSize.width * currentScale, height: baseSize.height * currentScale)
        var frame = window.frame
        frame.size = newSize
        window.setFrame(frame, display: true)
    }

    @objc private func triggerAction(_ sender: NSMenuItem) {
        guard let animId = sender.representedObject as? String else { return }
        let escapedId = animId.replacingOccurrences(of: "\"", with: "\\\"")
        let label = (animationEnglish[animId] ?? animId).replacingOccurrences(of: "\"", with: "\\\"")
        webView.evaluateJavaScript("window.playPetAnimation && window.playPetAnimation(\"\(escapedId)\", \"\(label)\", true);", completionHandler: nil)
    }

    private let categoryEnglish: [String: String] = [
        "待机": "Idle",
        "移动": "Movement",
        "拖拽": "Dragging",
        "玩耍": "Play",
        "才艺表演": "Talents & Magic",
        "余额": "Balance",
        "吃喝": "Food & Snacks",
        "工作状态": "Work",
        "手工节日": "Crafts & Holidays",
        "模仿动物": "Animal Vibes",
        "小动作": "Quick Actions",
        "日常起居": "Daily Routine",
        "娱乐休闲": "Leisure",
        "时节": "Seasons",
        "转向": "Turning",
        "换装造型": "Outfits",
        "魔法特效": "Magic Effects",
        "碎碎念": "Chitter-Chatter",
        "点击回应": "Click Reactions",
        "礼仪致意": "Greetings",
        "情绪反应": "Emotions"
    ]

    private let animationEnglish: [String: String] = [
        "待机呼吸休闲": "Idle Breathing",
        "原地小憩沉眠": "Take a Nap",
        "螃蟹走路": "Sideways Walk",
        "原地左转奔跑": "Turn & Run",
        "原地漂浮踏步": "Floating Steps",
        "被鼠标拖拽悬空反馈": "Dragged in Air",
        "下五子棋": "Play Gomoku",
        "原地专心玩魔方": "Solve Rubik's Cube",
        "原地蹲下玩玩具汽车": "Play with Toy Car",
        "吹气球": "Blow Balloon",
        "抽陀螺": "Spinning Top",
        "玩水枪": "Water Gun",
        "玩游戏气急败坏": "Rage Quit Game",
        "荡秋千": "Swing",
        "骑木马": "Rocking Horse",
        "优雅猫耳娘舞": "Graceful Cat-Ear Dance",
        "凭空生花": "Conjure Flower",
        "变鸽子": "Conjure Dove",
        "可爱宅舞": "Cute Idol Dance",
        "小提琴演奏": "Play Violin",
        "扑克魔术": "Card Trick",
        "轻快摇摆舞": "Swing Dance",
        "余额-分文不剩": "Balance: Penniless",
        "余额-数金皱眉": "Balance: Counting Coins",
        "余额-袋空如洗": "Balance: Empty Pouch",
        "余额-金袋叮当": "Balance: Jingling Pouch",
        "余额-钱袋如常": "Balance: Normal Pouch",
        "余额-钱袋满溢": "Balance: Overflowing Pouch",
        "偷吃零食被抓住": "Caught Sneaking Snacks",
        "吃Token": "Eat Tokens",
        "吃冰淇淋融化": "Melting Ice Cream",
        "吃午餐": "Eat Lunch",
        "吃大闸蟹": "Eat Crab",
        "吃年糕": "Eat Rice Cake",
        "吃早餐": "Eat Breakfast",
        "吃晚餐": "Eat Dinner",
        "吃汤圆": "Eat Sweet Dumplings",
        "吃白饭": "Eat Rice",
        "吃粽子": "Eat Zongzi",
        "吃糖葫芦": "Eat Tanghulu",
        "吃腊八粥": "Eat Laba Porridge",
        "吃西瓜": "Eat Watermelon",
        "吃重阳糕": "Eat Chongyang Cake",
        "吃长寿面": "Eat Longevity Noodles",
        "吃青团": "Eat Green Rice Ball",
        "吃饺子": "Eat Dumplings",
        "大口吃零食": "Munching Snacks",
        "涮火锅": "Hot Pot",
        "写代码": "Write Code",
        "工作状态-原地踱步张望": "Pacing & Looking Around",
        "工作状态-忙碌点按": "Busy Clicking",
        "工作状态-思考冒泡": "Thinking Bubbles",
        "工作状态-清点归档": "Sorting & Archiving",
        "工作状态-雀跃庆祝": "Celebrate",
        "轻快记录": "Taking Notes",
        "写福字": "Calligraphy",
        "拆礼物": "Unwrap Gift",
        "插茱萸赏菊": "Autumn Flowers",
        "收红包": "Receive Red Envelope",
        "放孔明灯": "Sky Lantern",
        "放孔明灯v2": "Sky Lantern v2",
        "放河灯v2": "River Lantern v2",
        "放河灯v3": "River Lantern v3",
        "放烟花": "Fireworks",
        "穿针乞巧": "Threading Needle",
        "舞狮头": "Lion Dance",
        "萌化小幽灵": "Cute Ghost",
        "装点圣诞树": "Decorate Christmas Tree",
        "讨糖南瓜灯": "Halloween Pumpkin",
        "动物环绕": "Surrounded by Animals",
        "用蓬松紫色猫尾拍打地面": "Swish Fluffy Tail",
        "原地敲击桌面互动": "Tap Desk",
        "原地跳跃抓碎头顶物品": "Jump & Smash",
        "原地重力下蹲压缩": "Squish & Crouch",
        "哈欠连天": "Yawning",
        "打瞌睡被惊醒": "Startled Awake",
        "晨间刷牙": "Brush Teeth",
        "照镜子": "Look in Mirror",
        "超大伸懒腰": "Big Stretch",
        "嘟嘴吹泡泡特效": "Blow Bubbles",
        "悠闲哼歌": "Humming",
        "堆雪人": "Build Snowman",
        "摇扇纳凉": "Cooling with Fan",
        "放风筝": "Fly Kite",
        "被落叶淹没": "Buried in Leaves",
        "小幅度原地360度旋转展示": "360° Spin",
        "整体换装试色": "Outfit Color Swap",
        "星星精灵现世": "Starlight Spirit",
        "蝴蝶蜜蜂环绕头顶开花": "Flowers & Butterflies",
        "是啊，吃什么": "What to Eat?",
        "深度思考碎碎念": "Deep Thought Muttering",
        "碎碎念-发呆碎碎念": "Daydreaming",
        "碎碎念-对屏碎碎念": "Chatting at Screen",
        "碎碎念-擦桌碎碎念": "Wiping Desk",
        "点击回应-傲娇生气": "Tsundere Pout",
        "点击回应-元气挥手": "Cheerful Wave",
        "点击回应-害羞惊讶": "Shy Surprise",
        "点击回应-开心跃动": "Happy Jump",
        "猫耳娘屈膝礼仪": "Curtsy Greeting",
        "被吓一跳": "Startled"
    ]

    @objc private func feedTokens() {
        webView.evaluateJavaScript("window.feedPet && window.feedPet('tokens');", completionHandler: nil)
    }

    @objc private func feedSnack() {
        webView.evaluateJavaScript("window.feedPet && window.feedPet('snack');", completionHandler: nil)
    }

    @objc private func centerPet() {
        guard let screenFrame = NSScreen.main?.visibleFrame else { return }
        stopPhysics()
        var frame = window.frame
        frame.origin = NSPoint(
            x: screenFrame.midX - frame.width / 2,
            y: screenFrame.minY
        )
        window.setFrame(frame, display: true)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "petBridge",
              let dict = message.body as? [String: Any],
              let type = dict["type"] as? String else { return }

        if type == "log", let msg = dict["message"] as? String {
            fputs("[JS] \(msg)\n", stderr)
            return
        }

        if type == "moveBy", let dx = dict["dx"] as? Double, let dy = dict["dy"] as? Double {
            guard !isDragging, physicsTimer == nil,
                  let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
            var frame = window.frame
            var nextX = frame.origin.x + CGFloat(dx)
            var nextY = frame.origin.y + CGFloat(dy)
            let minX = screenFrame.minX
            let maxX = screenFrame.maxX - frame.width
            var hitEdge = false
            if nextX <= minX {
                nextX = minX
                hitEdge = true
            } else if nextX >= maxX {
                nextX = maxX
                hitEdge = true
            }
            nextY = max(screenFrame.minY, min(screenFrame.maxY - frame.height, nextY))
            frame.origin = NSPoint(x: nextX, y: nextY)
            window.setFrame(frame, display: true)
            if hitEdge {
                webView.evaluateJavaScript("window.onHitScreenEdge && window.onHitScreenEdge();", completionHandler: nil)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
