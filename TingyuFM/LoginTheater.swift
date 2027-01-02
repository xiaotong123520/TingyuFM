import SwiftUI

/// The artwork and fields share one coordinate system. No credentials enter the animation.
struct LoginTheaterView: View {
    let mode: LoginMotion.Mode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var motion = LoginMotion()
    @State private var resting = false

    static let stageHeight: CGFloat = 160
    static let fieldHeight: CGFloat = 50
    static let gap: CGFloat = 10

    var body: some View {
        TimelineView(.animation(minimumInterval: resting ? 1.0 / 15 : nil,
                                paused: reduceMotion || phase != .active)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let frame = motion.frame(at: now + (reduceMotion ? 10 : 0))
            let pose = Pose(frame: frame, mode: motion.mode, clock: reduceMotion ? 0 : now)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    pose.draw(&context, width: size.width)
                }
                Text(pose.line)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.ink)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.white, in: .capsule)
                    .shadow(color: .black.opacity(0.08), radius: 5, y: 2)
                    .padding(.trailing, 58).padding(.leading, 6).padding(.top, 5)
            }
        }
        .onChange(of: mode, initial: true) { _, next in
            motion.change(to: next, at: ProcessInfo.processInfo.systemUptime)
            resting = false
        }
        .task(id: mode) {
            let delay: Double = mode == .code ? 8.5 : mode == .finishing ? 1.4 : 1
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            resting = true
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Pose {
        let frame: LoginMotion.Frame
        let mode: LoginMotion.Mode
        let clock: CGFloat
        var t: CGFloat { frame.t }
        var peek: CGFloat { frame.peek }
        var secret: Bool { frame.acting }
        var celebrating: Bool { mode == .celebrate }
        func ease(_ a: CGFloat, _ b: CGFloat) -> CGFloat { frame.ease(a,b) }

        func glance(_ delay: CGFloat) -> CGFloat {
            guard secret else { return 0 }
            return ease(0.24 + delay, 0.62 + delay) - ease(4.38 + delay, 4.68 + delay)
        }
        enum Scene {
            case welcome, peek, lookAway, grin, turn, reach, discover, windup, strike, squash, rebound, laugh, rest, celebrate
        }
        var scene: Scene {
            if celebrating { return .celebrate }
            if !secret && (mode == .code || mode == .finishing) { return .rest }
            guard secret else { return mode == .email ? .peek : .welcome }
            switch t {
            case ..<1.8: return .lookAway
            case ..<2.55: return .grin
            case ..<2.95: return .turn
            case ..<3.94: return .reach
            case ..<4.58: return .discover
            case ..<5.03: return .windup
            case ..<5.25: return .strike
            case ..<5.48: return .squash
            case ..<5.98: return .rebound
            case ..<7.98: return .laugh
            default: return .rest
            }
        }
        var hit: Bool { scene == .squash }
        var laugh: Bool { scene == .laugh || celebrating }
        var line: String {
            if mode == .finishing { return "正在验证，马上就好…" }
            switch scene {
            case .rest: return "验证码可从邮件中获取"
            case .welcome: return "来了？就等你开播啦！"
            case .peek: return "脖子有点长，别介意，我就看一眼"
            case .lookAway: return "哎，左边那是什么？"
            case .grin, .turn, .reach, .discover: return "嘘，我就看一眼……"
            case .windup, .strike: return "挂件：…………"
            case .squash, .rebound: return "挂件：手往哪儿伸！"
            case .laugh: return "哈哈哈哈，活该！"
            case .celebrate: return "登录成功，一起听歌吧！"
            }
        }

        func draw(_ c: inout GraphicsContext, width w: CGFloat) {
            let ink = Color(red: 0.16, green: 0.13, blue: 0.21)
            let purple = Color(red: 0.39, green: 0.28, blue: 0.88)
            let gold = Color(red: 1, green: 0.77, blue: 0.23)
            let teal = Color(red: 0.20, green: 0.65, blue: 0.57)
            let scale = min(1, w / 300)
            let center = w * 0.47
            let bob = sin(clock * 3) * 1.5
            let left = frame.lean
            let ground = LoginTheaterView.stageHeight - 12
            let emailY = LoginTheaterView.stageHeight + LoginTheaterView.gap + LoginTheaterView.fieldHeight / 2
            let codeY = emailY + LoginTheaterView.fieldHeight + LoginTheaterView.gap

            func shape(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                       _ radius: CGFloat, _ color: Color) {
                let rect = CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
                c.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
            }
            func stroke(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ size: CGFloat, via: CGPoint? = nil) {
                var path = Path()
                path.move(to: a)
                if let via { path.addQuadCurve(to: b, control: via) } else { path.addLine(to: b) }
                c.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: size, lineCap: .round))
            }
            func face(_ x: CGFloat, _ y: CGFloat, delay: CGFloat, smile: CGFloat, isBox: Bool = false) {
                let look = glance(delay)
                let cycle = (clock + delay * 9).truncatingRemainder(dividingBy: 3.7)
                let blink = isBox && !secret && !celebrating ? 0 : max(0, 1 - abs(cycle - 2.3) / 0.105)
                let shock = secret ? ease(5.18,5.29) - ease(5.45,5.7) : 0
                let shut = max(blink, laugh ? smile : 0)
                let open = 1 - shut
                for side: CGFloat in [-1, 1] {
                    let eye = x + side * 8
                    shape(eye, y, 14, 1 + 14*open, 7, .white.opacity(open))
                    let pupil = eye + 3 - look * 6
                    shape(pupil, y + (isBox ? 0 : peek) * 3 * open, 6, 1 + 6*open, 3, ink.opacity(open))
                    stroke(.init(x: eye-5, y: y), .init(x: eye+5, y: y), ink.opacity(shut), 2,
                           via: .init(x: eye, y: y-5*shut))
                    let brow = y - 10 - shock*3 + smile*2
                    stroke(.init(x: eye, y: brow), .init(x: eye+side*6, y: brow-2-smile*2), ink, 2)
                }
                let grin = smile * (1 - shock)
                let mouth = max(shock, grin)
                stroke(.init(x:x-5,y:y+10), .init(x:x+5,y:y+10), ink.opacity(1-mouth), 2,
                       via:.init(x:x,y:y+16))
                shape(x, y+12, 11+15*grin, 2+10*mouth+3*shock, 6, ink.opacity(mouth))
                shape(x, y+15, 9, 5, 3, Color.pink.opacity(mouth))
                shape(x, y+9, 21*grin, 4, 2, Color.white.opacity(grin))
            }

            shape(center, ground, 252 * scale, 8, 4, ink.opacity(0.09))
            let redX = center - 101 * scale
            let neckX = center - 37 * scale
            let boxX = center + 31 * scale
            let guardX = center + 94 * scale + 5 * sin(clock * 2) - 14 * frame.swing
            let jump = celebrating ? abs(sin(t * 10)) * 10 : 0
            let giggle = celebrating ? 1 : (secret ? ease(5.86,6.12) - ease(7.78,8.1) : 0)
            let chuckle = giggle * abs(sin(t * 13)) * 4
            let base = c
            func caption(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
                c.draw(Text(text).font(.system(size: size, weight: .bold)).foregroundColor(ink),
                       at: CGPoint(x: x, y: y))
            }
            func legs(_ x: CGFloat, _ bottom: CGFloat) {
                for side: CGFloat in [-1, 1] {
                    let foot = x + side * 10
                    stroke(.init(x: foot, y: bottom-23), .init(x: foot, y: bottom), ink, 2)
                    stroke(.init(x: foot, y: bottom), .init(x: foot+side*5, y: bottom), ink, 2)
                }
            }

            // Headphones, a slice of melon and a full belly laugh.
            let ry = ground - 34 - chuckle - jump + sin(clock*2.6)
            legs(redX, ground-jump)
            shape(redX, ry-3, 55, 55, 27, ink)
            shape(redX, ry, 52, 52, 26, .brand)
            for side: CGFloat in [-1, 1] { shape(redX+side*25, ry, 8, 18, 4, ink) }
            face(redX, ry-5, delay: 0, smile: secret ? 1 - ease(0,0.28) + giggle + ease(8.1,8.5) : 1)
            if laugh {
                shape(redX, ry+9, 35, 19, 9, ink)
                shape(redX, ry+3, 30, 4, 2, .white)
                shape(redX, ry+15, 18, 6, 3, .pink)
            }
            if secret && t > 1.6 && t < 8.18 {
                c.opacity = ease(1.6,1.87) - ease(7.89,8.18)
                let melon = redX + 19 - chuckle
                stroke(.init(x:redX+22,y:ry+1), .init(x:melon,y:ry+13), ink, 2,
                       via:.init(x:redX+34,y:ry+8))
                caption("🍉", melon, ry+12, 18)
                c = base
            } else if scene == .lookAway { caption("♫", redX, 67+bob, 18) }

            // Stretch from a fixed collar. The other actors keep looking left.
            let hx = neckX + (w-29-neckX)*peek - 20*left
            let hy = 71 + (emailY-71)*peek + bob - jump
            stroke(.init(x:neckX,y:135), .init(x:hx,y:hy), purple, 16,
                   via: .init(x:neckX+peek*78,y:85-peek*110))
            shape(neckX, 133, 41, 30, 7, purple)
            for side: CGFloat in [-1, 1] {
                stroke(.init(x:neckX,y:125), .init(x:neckX+side*13,y:118), .white, 5)
            }
            stroke(.init(x:neckX,y:126), .init(x:neckX,y:142), .orange, 6)
            shape(hx, hy, 45, 46, 15, purple)
            shape(hx, hy-18, 47, 13, 6, .indigo)
            if scene == .laugh {
                for side: CGFloat in [-1, 1] {
                    shape(hx+side*18, hy+10, 17+chuckle, 16, 8, purple)
                    shape(hx+side*9, hy-3, 10, 2, 1, ink)
                }
                caption("﹏", hx, hy+6, 13)
            } else { face(hx, hy-3, delay: 0.09, smile: celebrating ? 1 : 0) }

            // Pivot around the feet, squash on contact and spring back.
            let turn = frame.turn
            let lift = frame.lift
            let height = frame.height
            let bottom = frame.bottom - jump
            let by = bottom - height/2
            let reach = frame.reach
            legs(boxX, ground-jump)
            if reach > 0 {
                // Stop just short of the trailing 54-point visibility control.
                let hand = frame.handPosition(width: w, codeY: codeY)
                let x = hand.x
                let y = hand.y
                c.opacity = min(1,reach*12)
                stroke(.init(x:boxX+16,y:by), .init(x:x,y:y), .orange, 5,
                       via:.init(x:x+16,y:by-17))
                shape(x,y,13,13,6,gold)
                shape(x-4,y+7,5,17,2,gold)
                c = base
            }
            c.translateBy(x: boxX, y: by)
            let side = sin(turn * .pi)
            c.rotate(by: .degrees(Double(-7*side + max(0,height-49)*0.5)))
            c.scaleBy(x: 1 - 0.56*side + max(0,49-height)*0.011, y: height/49)
            shape(0,-24,31,10,5,ink)
            shape(0,0,51,49,7,gold)
            shape(0,20,49,6,3,.orange)
            // Keep the casing visible in profile while the face rotates out of view.
            c.translateBy(x: (turn > 0.5 ? -12 : 12)*side, y: 0)
            c.scaleBy(x: 1 - 0.96*side, y: 1)
            c.opacity = 1 - LoginMotion.ease(side,0.84,1)
            if turn > 0.5 {
                shape(0,-13,23,6,3,.white.opacity(0.45))
                for i in -2...2 { shape(CGFloat(i)*7,5,3,16,1,ink.opacity(0.4)) }
            } else if scene == .laugh || scene == .rebound {
                shape(4,-25,20,13,6,.orange)
                caption("×",4,-25,13)
                caption("＞  🌀",0,-5,15)
                shape(0,11,30,10,4,ink)
                for i in -2...2 { shape(CGFloat(i)*5,11,4,6,1,.white) }
            } else {
                face(0,-5,delay: 0.14, smile: celebrating ? 1 : lift, isBox: true)
                if !celebrating {
                    for side: CGFloat in [-1,1] {
                        let y: CGFloat = lift > 0.5 ? -9 : -8
                        shape(side*8,y-5,18,12,2,gold)
                        stroke(.init(x:side*2,y:y+2),.init(x:side*15,y:y-lift*4),ink,2)
                    }
                    if lift < 0.5 { shape(0,8,17,9,3,gold); shape(0,8,12,2,1,ink) }
                }
            }
            c = base
            if scene == .laugh {
                caption("✦",boxX-20+sin(t*5)*4,by-35,14)
                caption("✧",boxX+19,by-33+bob,16)
            }

            // The guard peers over the glasses, raises an open palm, then strikes.
            let gy = 62 + bob - jump
            let raised = frame.raised
            let down = frame.down
            stroke(.init(x:center+94*scale,y:0), .init(x:guardX,y:gy), ink.opacity(0.45), 1)
            shape(guardX,gy-21,10,14,5,teal)
            shape(guardX,gy,43,43,14,teal)
            face(guardX,gy-3,delay: 0.18, smile: celebrating ? 1 : raised)
            let notice = secret ? ease(3.94,4.22) - ease(5.7,6.1) : peek
            let glassesY = gy-3 + notice*8 - raised*24
            shape(guardX,glassesY-4,36,3,1,ink)
            for side: CGFloat in [-1,1] {
                let x = guardX+side*8
                shape(x,glassesY,15,10,4,ink)
                stroke(.init(x:x-4,y:glassesY+2),.init(x:x-1,y:glassesY-2),.white.opacity(0.6),1)
            }
            if raised > 0 {
                c.opacity = min(1, raised*4)
                let px = guardX+28*raised + (boxX-guardX-28)*down
                let anticipation = ease(4.84,5.03) - ease(5.03,5.2)
                let py = gy+8-38*raised + (bottom-height-gy+30)*down - 7*anticipation
                stroke(.init(x:guardX+14,y:gy+7), .init(x:px,y:py), teal, 5,
                       via:.init(x:guardX+39,y:gy+10+55*down))
                c.translateBy(x:px,y:py)
                c.scaleBy(x: raised, y: raised)
                c.rotate(by:.degrees(-90*Double(down) + 18*Double(anticipation)))
                shape(0,0,19,17,7,teal)
                for i in -2...2 {
                    let finger = CGFloat(i)
                    shape(finger*4,-8,3.5,17-abs(finger)*3,2,teal)
                }
                c = base
            }
            if hit {
                let pop = ease(5.25,5.31)
                c.opacity = 1 - ease(5.36,5.48)
                caption("💥",boxX-23,by-17,20+19*pop)
                c = base
            }
            if celebrating {
                for i in 0..<14 {
                    let x = CGFloat(i)*w/14 + 5
                    let y = (CGFloat(i*37)+t*120).truncatingRemainder(dividingBy: 148)
                    shape(x,y,4,7,2,[purple,gold,teal,Color.brand][i%4])
                }
            }
        }
    }
}
