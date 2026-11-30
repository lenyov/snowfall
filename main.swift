import Cocoa
import ServiceManagement

// MARK: - Настройки (хранятся в UserDefaults, переживают перезапуск)

enum Settings {
    private static let d = UserDefaults.standard

    static var enabled: Bool {
        get { d.object(forKey: "enabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "enabled") }
    }
    /// 0.05 ... 1.0
    static var intensity: Double {
        get { d.object(forKey: "intensity") as? Double ?? 0.5 }
        set { d.set(newValue, forKey: "intensity") }
    }
    /// 0.3 ... 2.0
    static var speed: Double {
        get { d.object(forKey: "speed") as? Double ?? 1.0 }
        set { d.set(newValue, forKey: "speed") }
    }
    /// false = снег под окнами приложений (поверх обоев и иконок), true = поверх всех окон
    static var aboveWindows: Bool {
        get { d.object(forKey: "aboveWindows") as? Bool ?? false }
        set { d.set(newValue, forKey: "aboveWindows") }
    }
    /// Снег скапливается на отмеченных виджетах
    static var shelvesEnabled: Bool {
        get { d.object(forKey: "shelvesEnabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "shelvesEnabled") }
    }
}

// MARK: - Хранилище областей виджетов (по экранам)

enum ShelfStore {
    /// Когда «начался снегопад» — от этого момента растут сугробы
    static var sessionStart = Date()
    private static let key = "shelves"

    static func screenKey(_ s: NSScreen) -> String {
        let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return n?.stringValue ?? s.localizedName
    }

    private static func all() -> [String: [[Double]]] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: [[Double]]] ?? [:]
    }

    static func load(_ s: NSScreen) -> [CGRect] {
        (all()[screenKey(s)] ?? []).compactMap {
            $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil
        }
    }

    static func save(_ rects: [CGRect], for s: NSScreen) {
        var a = all()
        a[screenKey(s)] = rects.map {
            [Double($0.origin.x), Double($0.origin.y), Double($0.width), Double($0.height)]
        }
        UserDefaults.standard.set(a, forKey: key)
    }

    static func hasAny() -> Bool {
        NSScreen.screens.contains { !load($0).isEmpty }
    }
}

// MARK: - Уровень снега на каждом виджете (0...1), хранится в памяти

enum SnowLevels {
    private static var items: [String: (level: Double, t0: Date)] = [:]

    static func current(_ key: String) -> Double {
        if let it = items[key] {
            return min(1, it.level + Date().timeIntervalSince(it.t0) / SnowCap.growDuration)
        }
        return min(1, Date().timeIntervalSince(ShelfStore.sessionStart) / SnowCap.growDuration)
    }

    static func set(_ key: String, level: Double) {
        items[key] = (max(0, min(1, level)), Date())
    }

    static func resetAll() {
        items.removeAll()
        ShelfStore.sessionStart = Date()
    }
}

// MARK: - Сугроб на верхнем крае виджета

enum SnowCap {
    static let overhang: CGFloat = 4
    static let maxHeight: CGFloat = 16
    /// За сколько секунд сугроб вырастает от нуля до максимума
    static let growDuration: CFTimeInterval = 150

    private static func smooth(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }

    /// Контур сугроба: одинаковое число точек при любой высоте — поэтому path можно анимировать.
    static func path(width: CGFloat, height: CGFloat, seed: Double) -> CGPath {
        let p = CGMutablePath()
        let x0 = -overhang, x1 = width + overhang
        let n = max(Int((x1 - x0) / 4), 8)
        p.move(to: CGPoint(x: x0, y: 0))
        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n)
            let x = x0 + t * (x1 - x0)
            let edge = min(t, 1 - t)
            let taper = smooth(min(edge / 0.06, 1))
            let a = sin(Double(x) * 0.045 + seed)
            let b = sin(Double(x) * 0.11 + seed * 1.7)
            let c = sin(Double(x) * 0.023 + seed * 0.6)
            let noise = max(CGFloat(0.55 + 0.2 * a + 0.12 * b + 0.13 * c), 0.15)
            p.addLine(to: CGPoint(x: x, y: height * taper * noise))
        }
        p.addLine(to: CGPoint(x: x1, y: 0))
        p.closeSubpath()
        return p
    }

    /// Маска для эмиттера: снежинки исчезают на верхнем крае виджета (и не летят под ним).
    static func maskPath(size: CGSize, shelves: [CGRect]) -> CGPath {
        var xs = Set<CGFloat>([0, size.width])
        for s in shelves {
            if s.minX > 0 && s.minX < size.width { xs.insert(s.minX) }
            if s.maxX > 0 && s.maxX < size.width { xs.insert(s.maxX) }
        }
        let sorted = xs.sorted()
        let path = CGMutablePath()
        for i in 0..<(sorted.count - 1) {
            let x0 = sorted[i], x1 = sorted[i + 1]
            if x1 - x0 < 0.5 { continue }
            let mid = (x0 + x1) / 2
            var top: CGFloat = 0
            for s in shelves where s.minX <= mid && mid <= s.maxX { top = max(top, s.maxY) }
            let h = size.height + 100 - top
            if h > 0 { path.addRect(CGRect(x: x0, y: top, width: x1 - x0, height: h)) }
        }
        return path
    }
}

// MARK: - Картинки: снежинка и трактор

func makeFlakeImage(size: Int = 64) -> CGImage? {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let colors = [
        CGColor(red: 1, green: 1, blue: 1, alpha: 1.0),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.85),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
    ] as CFArray
    guard let gradient = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 0.45, 1.0]) else { return nil }
    let c = CGPoint(x: size / 2, y: size / 2)
    ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0,
                           endCenter: c, endRadius: CGFloat(size) / 2, options: [])
    return ctx.makeImage()
}

/// Плоский минималистичный трактор, смотрит вправо. Размер 52×34 pt.
func makeTractorImage() -> CGImage? {
    let s: CGFloat = 2
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: Int(52 * s), height: Int(34 * s), bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.scaleBy(x: s, y: s)

    let red = CGColor(red: 0.84, green: 0.30, blue: 0.22, alpha: 1)
    let dark = CGColor(gray: 0.16, alpha: 1)
    let steel = CGColor(gray: 0.45, alpha: 1)
    let glass = CGColor(red: 0.74, green: 0.87, blue: 0.95, alpha: 1)

    func round(_ r: CGRect, _ rad: CGFloat, _ c: CGColor) {
        ctx.setFillColor(c)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil))
        ctx.fillPath()
    }

    round(CGRect(x: 36, y: 22, width: 3, height: 9), 1, dark)          // выхлопная труба
    round(CGRect(x: 18, y: 11, width: 26, height: 13), 3, red)         // капот
    round(CGRect(x: 5, y: 16, width: 17, height: 16), 3, red)          // кабина
    round(CGRect(x: 8, y: 20, width: 11, height: 9), 2, glass)         // окно
    round(CGRect(x: 41, y: 9, width: 8, height: 3), 1, steel)          // рука отвала
    round(CGRect(x: 48, y: 2, width: 4, height: 20), 1.5, dark)        // отвал

    ctx.setFillColor(dark);  ctx.fillEllipse(in: CGRect(x: 2, y: 1, width: 24, height: 24))   // заднее колесо
    ctx.setFillColor(steel); ctx.fillEllipse(in: CGRect(x: 9, y: 8, width: 10, height: 10))
    ctx.setFillColor(dark);  ctx.fillEllipse(in: CGRect(x: 32, y: 1, width: 16, height: 16))  // переднее колесо
    ctx.setFillColor(steel); ctx.fillEllipse(in: CGRect(x: 37, y: 6, width: 6, height: 6))
    return ctx.makeImage()
}

// MARK: - Снежный шарик

final class Ball {
    static let R: CGFloat = 44          // радиус «базового» слоя; размер меняется масштабом
    static let maxR: CGFloat = 44

    let container: CALayer
    let size: CGSize
    let shelves: [CGRect]
    var pos: CGPoint
    var vel = CGPoint.zero
    var r: CGFloat
    var held = false
    var target = CGPoint.zero
    var item: CapItem?
    var startLevel = 0.0
    var currentLevel = 0.0
    let startTime = CACurrentMediaTime()
    let born = CACurrentMediaTime()
    var restFor: CFTimeInterval = 0
    var onFloor = false
    var fading = false

    init(host: CALayer, size: CGSize, shelves: [CGRect], pos: CGPoint, r: CGFloat) {
        self.size = size
        self.shelves = shelves
        self.pos = pos
        self.r = r
        self.container = Ball.makeLayer()
        host.addSublayer(container)
    }

    static func makeLayer() -> CALayer {
        let c = CALayer()
        c.bounds = CGRect(x: 0, y: 0, width: R * 2, height: R * 2)
        c.shadowColor = CGColor(gray: 0, alpha: 1)
        c.shadowOpacity = 0.22
        c.shadowRadius = 5
        c.shadowOffset = CGSize(width: 0, height: -3)
        let inner = c.bounds.insetBy(dx: 2, dy: 2)
        c.shadowPath = CGPath(ellipseIn: inner, transform: nil)

        let g = CAGradientLayer()
        g.type = .radial
        g.frame = inner
        g.colors = [
            CGColor(gray: 1, alpha: 1),
            CGColor(red: 0.91, green: 0.95, blue: 1.0, alpha: 1),
            CGColor(red: 0.78, green: 0.85, blue: 0.95, alpha: 1)
        ]
        g.locations = [0, 0.65, 1]
        g.startPoint = CGPoint(x: 0.38, y: 0.66)
        g.endPoint = CGPoint(x: 1.0, y: 0.0)
        g.cornerRadius = inner.width / 2
        g.masksToBounds = true
        c.addSublayer(g)
        return c
    }

    func apply() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.position = pos
        container.transform = CATransform3DMakeScale(r / Ball.R, r / Ball.R, 1)
        CATransaction.commit()
    }
}

// MARK: - Окно-«сугроб» (принимает мышь только в узкой полосе над виджетом)

final class CapPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class CapView: NSView {
    var onDown: ((NSPoint) -> Void)?
    var onDrag: ((NSPoint) -> Void)?
    var onUp: ((NSPoint) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onDown?(NSEvent.mouseLocation) }
    override func mouseDragged(with event: NSEvent) { onDrag?(NSEvent.mouseLocation) }
    override func mouseUp(with event: NSEvent) { onUp?(NSEvent.mouseLocation) }
}

final class CapItem {
    let key: String
    let rect: CGRect
    let screen: NSScreen
    let panel: CapPanel
    let layer: CAShapeLayer
    let seed: Double
    var busy = false

    init(key: String, rect: CGRect, screen: NSScreen, panel: CapPanel, layer: CAShapeLayer, seed: Double) {
        self.key = key; self.rect = rect; self.screen = screen
        self.panel = panel; self.layer = layer; self.seed = seed
    }
}

// MARK: - Контроллер снега

final class SnowController {
    private var windows: [NSWindow] = []
    private var emitters: [CAEmitterLayer] = []
    private var caps: [CapItem] = []
    private var tractorPanels: [NSPanel] = []
    private var balls: [Ball] = []
    private var heldBall: Ball?
    private var overlayLayers: [String: CALayer] = [:]
    private var shelvesByScreen: [String: [CGRect]] = [:]
    private var timer: Timer?
    private var lastTick = CACurrentMediaTime()
    private var generation = 0

    private let flake = makeFlakeImage()
    private let tractorImage = makeTractorImage()

    private func windowLevel() -> NSWindow.Level {
        if Settings.aboveWindows { return .floating }
        // Прямо над иконками рабочего стола, но под окнами приложений
        return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    }
    private func capLevel() -> NSWindow.Level { NSWindow.Level(rawValue: windowLevel().rawValue + 1) }
    private func tractorLevel() -> NSWindow.Level { NSWindow.Level(rawValue: windowLevel().rawValue + 2) }

    func rebuild() {
        tearDown()
        guard Settings.enabled else { return }
        for screen in NSScreen.screens { addWindow(for: screen) }
    }

    func tearDown() {
        generation += 1
        timer?.invalidate(); timer = nil
        for b in balls { b.container.removeFromSuperlayer() }
        balls.removeAll()
        heldBall = nil
        for c in caps { c.panel.orderOut(nil); c.panel.close() }
        caps.removeAll()
        for p in tractorPanels { p.orderOut(nil); p.close() }
        tractorPanels.removeAll()
        for w in windows { w.orderOut(nil); w.close() }
        windows.removeAll()
        emitters.removeAll()
        overlayLayers.removeAll()
        shelvesByScreen.removeAll()
    }

    func applyLevel() {
        for w in windows { w.level = windowLevel() }
        for c in caps { c.panel.level = capLevel() }
        for p in tractorPanels { p.level = tractorLevel() }
    }

    /// Интенсивность и скорость меняются множителями слоя — это почти бесплатно.
    func applySettings() {
        let speed = Float(Settings.speed)
        for e in emitters {
            e.velocity = speed
            e.lifetime = 1.0 / speed
            // Компенсируем рост времени жизни, чтобы плотность зависела только от интенсивности
            e.birthRate = Float(Settings.intensity) * speed
        }
    }

    // MARK: Окна и слои

    private func addWindow(for screen: NSScreen) {
        let frame = screen.frame
        let sk = ShelfStore.screenKey(screen)
        let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered,
                         defer: false, screen: screen)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true          // клики проходят сквозь снег
        w.isReleasedWhenClosed = false
        w.level = windowLevel()
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        w.setFrame(frame, display: false)

        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.layer = CALayer()
        view.wantsLayer = true
        w.contentView = view

        let emitter = makeEmitter(size: frame.size, scale: screen.backingScaleFactor)
        view.layer?.addSublayer(emitter)
        emitters.append(emitter)
        if let l = view.layer { overlayLayers[sk] = l }

        // Сугробы на виджетах
        let shelves = Settings.shelvesEnabled ? ShelfStore.load(screen) : []
        shelvesByScreen[sk] = shelves
        if !shelves.isEmpty {
            let mask = CAShapeLayer()
            mask.frame = emitter.bounds
            mask.path = SnowCap.maskPath(size: frame.size, shelves: shelves)
            mask.fillColor = CGColor(gray: 0, alpha: 1)
            emitter.mask = mask
            for s in shelves { makeCapItem(screen: screen, rect: s) }
        }

        w.orderFrontRegardless()
        windows.append(w)
        applySettings()
    }

    private func makeCapItem(screen: NSScreen, rect: CGRect) {
        let key = ShelfStore.screenKey(screen) + ":\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"
        let o = screen.frame.origin
        let frame = NSRect(x: o.x + rect.minX - SnowCap.overhang, y: o.y + rect.maxY - 1,
                           width: rect.width + 2 * SnowCap.overhang, height: SnowCap.maxHeight + 6)

        let panel = CapPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = capLevel()
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.setFrame(frame, display: false)

        let view = CapView(frame: NSRect(origin: .zero, size: frame.size))
        view.layer = CALayer()
        view.wantsLayer = true
        panel.contentView = view

        let cap = CAShapeLayer()
        cap.frame = CGRect(x: SnowCap.overhang, y: 0, width: rect.width, height: SnowCap.maxHeight + 2)
        cap.fillColor = CGColor(gray: 1, alpha: 0.93)
        cap.shadowColor = CGColor(gray: 0, alpha: 1)
        cap.shadowOpacity = 0.18
        cap.shadowRadius = 2
        cap.shadowOffset = CGSize(width: 0, height: -1)
        view.layer?.addSublayer(cap)

        let seed = Double(rect.minX) * 0.013 + Double(rect.maxY) * 0.007
        let item = CapItem(key: key, rect: rect, screen: screen, panel: panel, layer: cap, seed: seed)
        caps.append(item)

        view.onDown = { [weak self, weak item] loc in if let item = item { self?.pressBegan(item, at: loc) } }
        view.onDrag = { [weak self] loc in self?.pressMoved(at: loc) }
        view.onUp = { [weak self, weak item] _ in if let item = item { self?.pressEnded(item) } }

        startGrowth(item)
        panel.orderFrontRegardless()
    }

    /// Сугроб растёт от текущего уровня до максимума одной GPU-анимацией.
    private func startGrowth(_ item: CapItem) {
        let layer = item.layer
        layer.removeAllAnimations()
        let w = item.rect.width
        let full = SnowCap.path(width: w, height: SnowCap.maxHeight, seed: item.seed)
        layer.path = full
        let level = SnowLevels.current(item.key)
        if level < 1 {
            let anim = CABasicAnimation(keyPath: "path")
            anim.fromValue = SnowCap.path(width: w, height: SnowCap.maxHeight * CGFloat(level), seed: item.seed)
            anim.toValue = full
            anim.duration = (1 - level) * SnowCap.growDuration
            layer.add(anim, forKey: "grow")
        }
    }

    private func updateCapShape(_ item: CapItem, level: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        item.layer.removeAllAnimations()
        item.layer.path = SnowCap.path(width: item.rect.width,
                                       height: SnowCap.maxHeight * CGFloat(level), seed: item.seed)
        CATransaction.commit()
    }

    // MARK: Шарик: зажали снег — катаем шарик, отпустили — он падает

    private func pressBegan(_ item: CapItem, at loc: NSPoint) {
        guard !item.busy, heldBall == nil else { return }
        let level = SnowLevels.current(item.key)
        guard level > 0.12 else { return }
        let sk = ShelfStore.screenKey(item.screen)
        guard let host = overlayLayers[sk] else { return }
        let o = item.screen.frame.origin
        let p = CGPoint(x: loc.x - o.x, y: loc.y - o.y)

        let b = Ball(host: host, size: item.screen.frame.size, shelves: shelvesByScreen[sk] ?? [], pos: p, r: 6)
        b.held = true
        b.target = p
        b.item = item
        b.startLevel = level
        b.currentLevel = level
        balls.append(b)
        heldBall = b
        b.apply()
        startTimer()
    }

    private func pressMoved(at loc: NSPoint) {
        guard let b = heldBall, let item = b.item else { return }
        let o = item.screen.frame.origin
        b.target = CGPoint(
            x: min(max(loc.x - o.x, b.r), b.size.width - b.r),
            y: min(max(loc.y - o.y, b.r), b.size.height - b.r))
    }

    private func pressEnded(_ item: CapItem) {
        guard let b = heldBall else { return }
        heldBall = nil
        b.held = false

        // Забрали часть снега с виджета — дальше он снова растёт
        SnowLevels.set(item.key, level: b.currentLevel)
        startGrowth(item)

        // Ограничиваем бросок и «ставим» шарик на виджет, если отпустили над ним
        let sp = hypot(b.vel.x, b.vel.y)
        if sp > 1600 { b.vel = CGPoint(x: b.vel.x * 1600 / sp, y: b.vel.y * 1600 / sp) }
        for s in b.shelves where b.pos.x >= s.minX && b.pos.x <= s.maxX && b.pos.y >= s.maxY - 2 {
            b.pos.y = max(b.pos.y, s.maxY + b.r)
        }
    }

    private func spawnBall(screen: NSScreen, center: CGPoint, r: CGFloat, vel: CGPoint) {
        let sk = ShelfStore.screenKey(screen)
        guard let host = overlayLayers[sk] else { return }
        let b = Ball(host: host, size: screen.frame.size, shelves: shelvesByScreen[sk] ?? [], pos: center, r: r)
        b.vel = vel
        balls.append(b)
        b.apply()
        startTimer()
    }

    // MARK: Простая физика шариков (таймер работает, только пока есть шарики)

    private func startTimer() {
        guard timer == nil else { return }
        lastTick = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func step() {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTick, 1.0 / 20.0)
        lastTick = now
        let g = CGFloat(dt)

        for b in balls {
            if b.held {
                // Шарик растёт, пока держим, и забирает снег с виджета
                let t = CGFloat(now - b.startTime)
                let newR = min(Ball.maxR, 6 + t * 26)
                if let item = b.item {
                    let growth = Double((newR - 6) / (Ball.maxR - 6))
                    let lvl = b.startLevel - growth * 0.65
                    if lvl > 0 {
                        b.r = newR
                        b.currentLevel = lvl
                    } else {
                        b.currentLevel = 0
                    }
                    updateCapShape(item, level: b.currentLevel)
                }
                let old = b.pos
                b.pos.x += (b.target.x - b.pos.x) * 0.4
                b.pos.y += (b.target.y - b.pos.y) * 0.4
                if g > 0 {
                    let vx = (b.pos.x - old.x) / g, vy = (b.pos.y - old.y) / g
                    b.vel = CGPoint(x: b.vel.x * 0.6 + vx * 0.4, y: b.vel.y * 0.6 + vy * 0.4)
                }
            } else {
                b.vel.y -= 1800 * g
                let prevBottom = b.pos.y - b.r
                b.pos.x += b.vel.x * g
                b.pos.y += b.vel.y * g

                if b.pos.x < b.r { b.pos.x = b.r; b.vel.x = abs(b.vel.x) * 0.5 }
                if b.pos.x > b.size.width - b.r { b.pos.x = b.size.width - b.r; b.vel.x = -abs(b.vel.x) * 0.5 }

                var floorY: CGFloat = 0
                for s in b.shelves where b.pos.x >= s.minX && b.pos.x <= s.maxX && prevBottom >= s.maxY - 4 {
                    floorY = max(floorY, s.maxY)
                }
                b.onFloor = false
                if b.pos.y - b.r <= floorY {
                    b.pos.y = floorY + b.r
                    b.onFloor = true
                    if b.vel.y < -80 { b.vel.y = -b.vel.y * 0.35 } else { b.vel.y = 0 }
                    b.vel.x *= max(0, 1 - 2.5 * g)
                }

                if b.onFloor && abs(b.vel.x) < 10 && abs(b.vel.y) < 5 { b.restFor += dt } else { b.restFor = 0 }
                if b.restFor > 2.5 || now - b.born > 14 { fadeOut(b) }
            }
            b.apply()
        }
    }

    private func fadeOut(_ b: Ball) {
        guard !b.fading else { return }
        b.fading = true
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = 0
        a.duration = 1.0
        b.container.opacity = 0
        b.container.add(a, forKey: "fade")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { [weak self, weak b] in
            guard let self = self, let b = b else { return }
            b.container.removeFromSuperlayer()
            self.balls.removeAll { $0 === b }
            if self.balls.isEmpty { self.timer?.invalidate(); self.timer = nil }
        }
    }

    // MARK: Трактор

    /// Запускает тракторы на всех виджетах, где есть снег. false — убирать нечего.
    func runTractors() -> Bool {
        let targets = caps.filter { !$0.busy && SnowLevels.current($0.key) > 0.03 }
        guard !targets.isEmpty else { return false }
        for c in targets { runTractor(on: c) }
        return true
    }

    private func runTractor(on item: CapItem) {
        item.busy = true
        let gen = generation
        let rect = item.rect
        let o = item.screen.frame.origin
        let pad: CGFloat = 70
        let tw: CGFloat = 52
        let base: CGFloat = 4                       // уровень верхнего края виджета внутри окна трактора
        let winW = rect.width + 2 * pad
        let winH: CGFloat = 84
        let level = SnowLevels.current(item.key)

        let frame = NSRect(x: o.x + rect.minX - pad, y: o.y + rect.maxY - base, width: winW, height: winH)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = tractorLevel()
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.setFrame(frame, display: false)

        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.layer = CALayer()
        view.wantsLayer = true
        panel.contentView = view

        // Время и траектория
        let bx0 = tw                                // отвал в начале пути
        let bxEnd = winW                            // отвал в конце пути
        let dist = bxEnd - bx0
        let T = CFTimeInterval(dist / 170)          // скорость 170 pt/с
        let start = CACurrentMediaTime() + 0.1
        let f1 = (pad - bx0) / dist                 // отвал дошёл до левого края виджета
        let f2 = (pad + rect.width + 4 - bx0) / dist // отвал дошёл до правого края
        let rE = min(30, 8 + 24 * CGFloat(level))   // итоговый размер снежного шара
        let rS: CGFloat = 2

        func keyframes(_ kp: String, _ values: [CGFloat], _ times: [CGFloat], dur: CFTimeInterval) -> CAKeyframeAnimation {
            let a = CAKeyframeAnimation(keyPath: kp)
            a.values = values.map { NSNumber(value: Double($0)) }
            a.keyTimes = times.map { NSNumber(value: Double($0)) }
            a.duration = dur
            a.beginTime = start
            a.fillMode = .both
            a.isRemovedOnCompletion = false
            return a
        }

        // Снежный шар, который трактор толкает перед собой и который растёт
        let pile = Ball.makeLayer()
        pile.position = CGPoint(x: bx0 + rS, y: base + rS)
        pile.transform = CATransform3DMakeScale(rS / Ball.R, rS / Ball.R, 1)
        view.layer?.addSublayer(pile)
        let pileDur = Double(f2) * T
        let k1 = f1 / f2
        pile.add(keyframes("position.x", [bx0 + rS, pad + rS, pad + rect.width + 4 + rE], [0, k1, 1], dur: pileDur), forKey: "px")
        pile.add(keyframes("position.y", [base + rS, base + rS, base + rE], [0, k1, 1], dur: pileDur), forKey: "py")
        pile.add(keyframes("transform.scale", [rS / Ball.R, rS / Ball.R, rE / Ball.R], [0, k1, 1], dur: pileDur), forKey: "ps")
        pile.add(keyframes("opacity", [0, 1, 1], [0, k1, 1], dur: pileDur), forKey: "po")

        // Трактор
        let tl = CALayer()
        tl.contents = tractorImage
        tl.contentsScale = 2
        tl.bounds = CGRect(x: 0, y: 0, width: tw, height: 34)
        tl.anchorPoint = CGPoint(x: 1, y: 0)
        tl.position = CGPoint(x: bx0, y: base - 1)
        view.layer?.addSublayer(tl)

        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = bx0
        move.toValue = bxEnd
        move.duration = T
        move.beginTime = start
        move.fillMode = .both
        move.isRemovedOnCompletion = false
        tl.add(move, forKey: "move")

        let fadeK1 = CGFloat(min(0.3 / T, 0.3)), fadeK2 = CGFloat(max(1 - 0.4 / T, 0.7))
        tl.add(keyframes("opacity", [0, 1, 1, 0], [0, fadeK1, fadeK2, 1], dur: T), forKey: "fade")

        // «Расчистка»: сугроб исчезает позади отвала
        let mask = CALayer()
        mask.anchorPoint = .zero
        mask.bounds = CGRect(x: 0, y: 0, width: rect.width + 200, height: SnowCap.maxHeight + 40)
        mask.backgroundColor = CGColor(gray: 0, alpha: 1)
        mask.position = CGPoint(x: bx0 - pad, y: -20)
        item.layer.mask = mask

        let clear = CABasicAnimation(keyPath: "position.x")
        clear.fromValue = bx0 - pad
        clear.toValue = bxEnd - pad
        clear.duration = T
        clear.beginTime = start
        clear.fillMode = .both
        clear.isRemovedOnCompletion = false
        mask.add(clear, forKey: "clear")

        tractorPanels.append(panel)
        panel.orderFrontRegardless()

        // Трактор столкнул шар с края виджета — дальше шар падает по физике
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1 + pileDur) { [weak self] in
            pile.removeFromSuperlayer()
            guard let self = self, self.generation == gen else { return }
            self.spawnBall(screen: item.screen,
                           center: CGPoint(x: rect.maxX + 4 + rE, y: rect.maxY + rE),
                           r: rE, vel: CGPoint(x: 140, y: 80))
        }

        // Конец работы: сугроб на виджете начинает расти заново
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 + T) { [weak self, weak panel] in
            if let panel = panel {
                panel.orderOut(nil)
                panel.close()
                self?.tractorPanels.removeAll { $0 === panel }
            }
            guard let self = self, self.generation == gen else { return }
            SnowLevels.set(item.key, level: 0)
            self.updateCapShape(item, level: 0)
            item.layer.mask = nil
            self.startGrowth(item)
            item.busy = false
        }
    }

    // MARK: Эмиттер снежинок

    private func makeEmitter(size: CGSize, scale: CGFloat) -> CAEmitterLayer {
        let e = CAEmitterLayer()
        e.frame = CGRect(origin: .zero, size: size)
        e.emitterShape = .line
        e.emitterPosition = CGPoint(x: size.width / 2, y: size.height + 20) // сверху за экраном
        e.emitterSize = CGSize(width: size.width * 1.15, height: 1)
        e.renderMode = .unordered

        let widthFactor = Float(size.width / 1440.0)

        // (масштаб, разброс масштаба, прозрачность, скорость pt/с, частота рождения)
        let tiers: [(CGFloat, CGFloat, Float, CGFloat, Float)] = [
            (0.10, 0.04, 0.50, 30, 9.0),
            (0.18, 0.06, 0.65, 55, 5.0),
            (0.30, 0.10, 0.45, 90, 2.0)
        ]

        var cells: [CAEmitterCell] = []
        var maxLifetime: Float = 0
        for t in tiers {
            let cell = CAEmitterCell()
            cell.contents = flake
            cell.contentsScale = scale
            cell.scale = t.0
            cell.scaleRange = t.1
            cell.color = CGColor(gray: 1, alpha: CGFloat(t.2))
            cell.alphaRange = 0.15
            cell.velocity = t.3
            cell.velocityRange = t.3 * 0.25
            cell.birthRate = t.4 * widthFactor
            cell.lifetime = Float((size.height + 60) / t.3)
            cell.emissionLongitude = -.pi / 2 + 0.06
            cell.emissionRange = 0.30
            maxLifetime = max(maxLifetime, cell.lifetime)
            cells.append(cell)
        }
        e.emitterCells = cells
        e.beginTime = CACurrentMediaTime() - CFTimeInterval(maxLifetime)
        return e
    }
}

// MARK: - Режим разметки виджетов

final class EditorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class ShelfEditorView: NSView {
    var rects: [CGRect]
    var onFinish: (() -> Void)?
    private var dragStart: CGPoint?
    private var dragRect: CGRect?

    init(frame: NSRect, rects: [CGRect]) {
        self.rects = rects
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()

        var all = rects
        if let d = dragRect { all.append(d) }
        for r in all {
            let path = NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14)
            NSColor.white.withAlphaComponent(0.18).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.9).setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: style
        ]
        let text = "Обведите мышью каждый виджет (потяните рамку по нему)\nКлик внутри рамки — удалить   •   Esc или Return — готово"
        let box = NSRect(x: bounds.midX - 280, y: 40, width: 560, height: 54)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).fill()
        (text as NSString).draw(in: box.insetBy(dx: 12, dy: 8), withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
        dragRect = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        dragRect = CGRect(x: min(s.x, p.x), y: min(s.y, p.y),
                          width: abs(s.x - p.x), height: abs(s.y - p.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let s = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        if hypot(p.x - s.x, p.y - s.y) < 5 {
            if let i = rects.lastIndex(where: { $0.contains(p) }) { rects.remove(at: i) }
        } else if let r = dragRect, r.width >= 40, r.height >= 30 {
            rects.append(r.integral)
        }
        dragStart = nil
        dragRect = nil
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        // 53 = Esc, 36 = Return, 76 = Enter
        if event.keyCode == 53 || event.keyCode == 36 || event.keyCode == 76 {
            onFinish?()
        } else {
            super.keyDown(with: event)
        }
    }
}

// MARK: - Приложение в строке меню

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let snow = SnowController()
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var shelvesItem: NSMenuItem!
    private var aboveItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var intensityLabel: NSTextField!
    private var speedLabel: NSTextField!
    private var rebuildWork: DispatchWorkItem?
    private var editors: [(NSScreen, EditorWindow, ShelfEditorView)] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        snow.rebuild()
        updateIcon()

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screenSlept),
                       name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(screenWoke),
                       name: NSWorkspace.screensDidWakeNotification, object: nil)

        let d = UserDefaults.standard
        if !d.bool(forKey: "loginConfigured") {
            try? SMAppService.mainApp.register()
            d.set(true, forKey: "loginConfigured")
        }
    }

    // MARK: Меню

    private func buildMenu() {
        let menu = NSMenu()
        menu.delegate = self

        toggleItem = NSMenuItem(title: "Снег включён", action: #selector(toggleSnow), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        let (iView, iLabel, _) = makeSliderView(min: 0.05, max: 1.0, value: Settings.intensity,
                                                action: #selector(intensityChanged(_:)))
        intensityLabel = iLabel
        let iItem = NSMenuItem(); iItem.view = iView
        menu.addItem(iItem)

        let (sView, sLabel, _) = makeSliderView(min: 0.3, max: 2.0, value: Settings.speed,
                                                action: #selector(speedChanged(_:)))
        speedLabel = sLabel
        let sItem = NSMenuItem(); sItem.view = sView
        menu.addItem(sItem)
        refreshLabels()

        menu.addItem(.separator())

        shelvesItem = NSMenuItem(title: "Снег скапливается на виджетах", action: #selector(toggleShelves), keyEquivalent: "")
        shelvesItem.target = self
        menu.addItem(shelvesItem)

        let edit = NSMenuItem(title: "Отметить виджеты…", action: #selector(startEditing), keyEquivalent: "")
        edit.target = self
        menu.addItem(edit)

        let tractor = NSMenuItem(title: "Убрать снег трактором 🚜", action: #selector(runTractor), keyEquivalent: "")
        tractor.target = self
        menu.addItem(tractor)

        let shake = NSMenuItem(title: "Стряхнуть снег с виджетов", action: #selector(shakeSnow), keyEquivalent: "")
        shake.target = self
        menu.addItem(shake)

        menu.addItem(.separator())

        aboveItem = NSMenuItem(title: "Поверх всех окон", action: #selector(toggleAbove), keyEquivalent: "")
        aboveItem.target = self
        menu.addItem(aboveItem)

        loginItem = NSMenuItem(title: "Запускать при входе в систему", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Выйти", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.menu = menu
        refreshMenuStates()
    }

    private func makeSliderView(min: Double, max: Double, value: Double,
                                action: Selector) -> (NSView, NSTextField, NSSlider) {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 46))
        let label = NSTextField(labelWithString: "")
        label.frame = NSRect(x: 16, y: 26, width: 208, height: 16)
        label.font = .menuFont(ofSize: 13)
        let slider = NSSlider(value: value, minValue: min, maxValue: max, target: self, action: action)
        slider.frame = NSRect(x: 16, y: 4, width: 208, height: 20)
        slider.isContinuous = true
        v.addSubview(label)
        v.addSubview(slider)
        return (v, label, slider)
    }

    private func refreshLabels() {
        intensityLabel.stringValue = "Интенсивность: \(Int((Settings.intensity * 100).rounded()))%"
        speedLabel.stringValue = String(format: "Скорость: %.1f×", Settings.speed)
    }

    private func loginIsOn() -> Bool {
        let s = SMAppService.mainApp.status
        return s == .enabled || s == .requiresApproval
    }

    private func refreshMenuStates() {
        toggleItem.state = Settings.enabled ? .on : .off
        shelvesItem.state = Settings.shelvesEnabled ? .on : .off
        aboveItem.state = Settings.aboveWindows ? .on : .off
        loginItem.state = loginIsOn() ? .on : .off
    }

    private func updateIcon() {
        let img = NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Снегопад")
        statusItem.button?.image = img
        statusItem.button?.appearsDisabled = !Settings.enabled
    }

    func menuWillOpen(_ menu: NSMenu) { refreshMenuStates() }

    // MARK: Действия

    @objc private func toggleSnow() {
        Settings.enabled.toggle()
        if editors.isEmpty { snow.rebuild() }
        refreshMenuStates()
        updateIcon()
    }

    @objc private func intensityChanged(_ s: NSSlider) {
        Settings.intensity = s.doubleValue
        refreshLabels()
        snow.applySettings()
    }

    @objc private func speedChanged(_ s: NSSlider) {
        Settings.speed = s.doubleValue
        refreshLabels()
        snow.applySettings()
    }

    @objc private func toggleShelves() {
        Settings.shelvesEnabled.toggle()
        refreshMenuStates()
        if Settings.shelvesEnabled && !ShelfStore.hasAny() {
            startEditing()      // областей ещё нет — сразу предлагаем отметить виджеты
        } else if editors.isEmpty {
            snow.rebuild()
        }
    }

    @objc private func shakeSnow() {
        SnowLevels.resetAll()
        if editors.isEmpty { snow.rebuild() }
    }

    @objc private func runTractor() {
        guard Settings.enabled, editors.isEmpty else { return }
        if !snow.runTractors() {
            let a = NSAlert()
            a.messageText = "Убирать пока нечего"
            a.informativeText = "Отметьте виджеты (пункт «Отметить виджеты…»), включите сугробы и подождите, пока на них нападёт снег."
            if #available(macOS 14.0, *) { NSApp.activate() }
            else { NSApp.activate(ignoringOtherApps: true) }
            a.runModal()
        }
    }

    @objc private func toggleAbove() {
        Settings.aboveWindows.toggle()
        snow.applyLevel()
        refreshMenuStates()
    }

    @objc private func toggleLogin() {
        do {
            if loginIsOn() { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert()
            a.messageText = "Не удалось изменить автозапуск"
            a.informativeText = "\(error.localizedDescription)\n\nПроверьте: Системные настройки → Основные → Объекты входа."
            a.runModal()
        }
        refreshMenuStates()
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    // MARK: Разметка виджетов

    @objc private func startEditing() {
        guard editors.isEmpty else { return }
        snow.tearDown()
        Settings.shelvesEnabled = true

        for screen in NSScreen.screens {
            let w = EditorWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered,
                                 defer: false, screen: screen)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

            let v = ShelfEditorView(frame: NSRect(origin: .zero, size: screen.frame.size),
                                    rects: ShelfStore.load(screen))
            v.onFinish = { [weak self] in self?.finishEditing() }
            w.contentView = v
            w.setFrame(screen.frame, display: false)
            w.makeKeyAndOrderFront(nil)
            w.makeFirstResponder(v)
            editors.append((screen, w, v))
        }
        if #available(macOS 14.0, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
    }

    private func finishEditing() {
        for (screen, w, v) in editors {
            ShelfStore.save(v.rects, for: screen)
            w.orderOut(nil)
            w.close()
        }
        editors.removeAll()
        SnowLevels.resetAll()
        refreshMenuStates()
        snow.rebuild()
    }

    // MARK: Система

    @objc private func screensChanged() {
        rebuildWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.editors.isEmpty else { return }
            self.snow.rebuild()
        }
        rebuildWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    @objc private func screenSlept() { snow.tearDown() }
    @objc private func screenWoke() { if editors.isEmpty { snow.rebuild() } }
}

// MARK: - Запуск

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // без иконки в Dock
app.run()
