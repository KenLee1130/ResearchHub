import Foundation

/// 番茄藤：日檢視左欄的專注紀錄。一條直線立在小時數字和色塊中間，藤纏著它從軸頂一路爬到「現在」，
/// 有番茄鐘紀錄的地方才結番茄，一顆 30 分鐘（含休息）。
///
/// 分兩步，都是純計算：`plants` 把相鄰的專注接成一株（一起結果的一段），`grow` 決定整天的藤與果；畫在 app 的
/// `TomatoVineView`。長相由種子決定（藤看哪天，果看幾點開始），所以每次打開都一樣，只往下接著長，不會重排。
public enum TomatoVine {
    /// 一顆番茄佔幾分鐘，含休息。整個 app 把時間換成番茄都用它（藤、月曆、@est 進度條、色塊上的「1/4」）。
    public static let minutesPerTomato = 30.0
    /// 倒數模式的休息不在紀錄裡，所以專注滿這麼久就是一顆（25 + 休息 5）
    static let roundMinutesPerTomato = 25.0
    /// 休息在這之內還算同一株（分鐘）
    public static let restGap = 15.0

    // MARK: - 專注紀錄 → 一株一株

    /// 一段連續的專注
    public struct Stretch: Equatable, Sendable {
        public let start: Date
        public let end: Date
        /// 還在進行中
        public let isLive: Bool
        /// 無限模式（正向計時）記的；false = 倒數的一輪
        public let isFlow: Bool

        public init(start: Date, end: Date, isLive: Bool = false, isFlow: Bool = false) {
            self.start = start; self.end = end; self.isLive = isLive; self.isFlow = isFlow
        }

        var minutes: Double { max(end.timeIntervalSince(start) / 60, 0) }
        /// 這段的專注幾分鐘紅一顆
        var pace: Double { isFlow ? TomatoVine.minutesPerTomato : TomatoVine.roundMinutesPerTomato }
        /// 這段值幾顆
        public var tomatoes: Double { minutes / pace }
    }

    public struct Plant: Equatable, Sendable {
        public private(set) var stretches: [Stretch]
        public var start: Date { stretches[0].start }
        public private(set) var end: Date
        public var isLive: Bool { stretches.contains(where: \.isLive) }
        /// 值幾顆番茄
        public var tomatoes: Double { stretches.reduce(0) { $0 + $1.tomatoes } }

        init(_ first: Stretch) { stretches = [first]; end = first.end }

        mutating func append(_ stretch: Stretch) {
            stretches.append(stretch)
            end = max(end, stretch.end)
        }

        /// 累積到第 `count` 顆時，是發芽後的第幾分鐘（中間的休息要算進去）；還沒發生的照最後一段的速度往下推。
        func minute(atTomato count: Double) -> Double {
            var rest = count
            for stretch in stretches where stretch.minutes > 0 {
                if rest <= stretch.tomatoes { return stretch.start.timeIntervalSince(start) / 60 + rest * stretch.pace }
                rest -= stretch.tomatoes
            }
            return end.timeIntervalSince(start) / 60 + rest * stretches[stretches.count - 1].pace
        }
    }

    public static func plants(from stretches: [Stretch]) -> [Plant] {
        var result: [Plant] = []
        for stretch in stretches.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, stretch.start.timeIntervalSince(last.end) <= restGap * 60 {
                result[result.count - 1].append(stretch)
            } else {
                result.append(Plant(stretch))
            }
        }
        return result
    }

    // MARK: - 長相（原點在直線上、軸的頂端，單位是點）

    public struct StemPoint: Equatable, Sendable {
        public let x: Double
        public let y: Double
        /// 在直線前面（false = 繞到後面）
        public let isFront: Bool
    }

    public struct Leaf: Equatable, Sendable {
        public enum Kind: Int, CaseIterable, Sendable { case blade, hook, trident }
        public let x: Double
        public let y: Double
        /// 往右長
        public let pointsRight: Bool
        public let size: Double
        /// 順時針轉幾度
        public let turn: Double
        public let kind: Kind
    }

    public struct Fruit: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let radius: Double
        /// 熟度 0…1：0 是花苞，1 是紅的
        public let ripeness: Double
    }

    /// 一串果子，掛在莖上的 (x, y)
    public struct Truss: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let fruits: [Fruit]
    }

    public struct Shape: Equatable, Sendable {
        public let stem: [StemPoint]
        public let leaves: [Leaf]
        public let trusses: [Truss]
        /// 還在往下爬（今天）
        public let isGrowing: Bool
        public let height: Double
    }

    /// `day` 是當天半夜，藤爬到 `until`。`y` 是某個時刻在軸上的位置：軸會收起沒事的深夜，藤照著軸長，不會斷開。
    public static func grow(day: Date, until: Date, isGrowing: Bool, plants: [Plant],
                            pointsPerMinute: Double, calendar: Calendar = .current, y: (Date) -> Double) -> Shape {
        let seed = self.seed(for: day, calendar: calendar)
        let height = max(y(until), 0)
        let stem = growStem(seed: seed, height: height)
        func stemX(_ y: Double) -> Double { stem[min(max(Int(y.rounded()), 0), stem.count - 1)].x }
        return Shape(stem: stem,
                     leaves: growLeaves(seed: seed, height: height, stemX: stemX),
                     trusses: plants.flatMap {
                         growTrusses(seed: self.seed(for: $0.start, calendar: calendar), plant: $0,
                                     top: y($0.start),
                                     pointsPerMinute: pointsPerMinute, stemX: stemX)
                     },
                     isGrowing: isGrowing, height: height)
    }

    /// 莖：一直往同一個方向繞，有時繞得緊，有時順著直線走一段。每 1 點取一個點。
    private static func growStem(seed: UInt32, height: Double) -> [StemPoint] {
        var points: [StemPoint] = []
        var angle = random(seed, 1) * 6
        for step in 0...Int(height) {
            let y = Double(step)
            let reach = 1.6 + 4 * wave(seed &+ 1, y / 17)
            points.append(StemPoint(x: reach * sin(angle), y: y, isFront: cos(angle) < 0))
            angle += 2 * .pi / (24 + 44 * wave(seed &+ 2, y / 29))
        }
        return points
    }

    /// 葉尖離直線最遠幾點：再長就會碰到左邊的小時數字、右邊的色塊
    static let maxReach = 20.0

    /// 葉：每片大約轉 137 度，所以正面看有長有短；越靠近尾端越小。
    private static func growLeaves(seed: UInt32, height: Double, stemX: (Double) -> Double) -> [Leaf] {
        var leaves: [Leaf] = []
        var y = 3.0
        var angle = random(seed, 2) * 6
        var i = 0
        while y < height {
            func r(_ n: Int) -> Double { random(seed &+ 3, i * 5 + n) }
            let facing = cos(angle)
            let taper = 0.3 + 0.7 * clamp((height - y) / 38)
            let foreshortening = 0.75 + 0.45 * min(max(abs(facing), 0.35), 0.95)
            let x = stemX(y)
            let room = maxReach - 1.6 - (facing >= 0 ? x : -x)   // 1.6：葉柄離莖的距離
            leaves.append(Leaf(x: x, y: y, pointsRight: facing >= 0,
                               size: min((10 + 7 * r(0)) * taper * foreshortening, room),
                               turn: 3 + 38 * r(1),
                               kind: Leaf.Kind(rawValue: Int(random(seed &+ UInt32(i * 31), 1) * 3)) ?? .blade))
            y += 7 + 13 * pow(r(2), 1.4)
            angle += 2.4 + (r(3) - 0.5) * 0.9
            i += 1
        }
        return leaves
    }

    /// 一株的果串：每串 1–5 顆，`top` 是這株開始的高度。過去的只畫有開始的；正在專注的那株多畫後面兩顆花苞。
    /// 沒有東西會超過這株的尾端（正在專注的就是「現在」）：剛開始的那顆先跟著尾端往下，到了自己的位置就停住。
    private static func growTrusses(seed: UInt32, plant: Plant, top: Double, pointsPerMinute: Double,
                                    stemX: (Double) -> Double) -> [Truss] {
        let bottom = top + max(plant.end.timeIntervalSince(plant.start) / 60 * pointsPerMinute, 0)
        let total = plant.tomatoes
        let sizes = [1, 2, 2, 3, 3, 4, 5]
        var trusses: [Truss] = []
        var side = random(seed, 3) < 0.5 ? -1.0 : 1.0
        var grown = 0
        var i = 0
        while Double(grown) < total {
            func r(_ n: Int) -> Double { random(seed &+ 4, i * 17 + n) }
            let size = sizes[Int(r(0) * 7)]
            let from = plant.minute(atTomato: Double(grown))
            let to = plant.minute(atTomato: Double(grown + 1))
            let y = top + (from + (0.03 + 0.3 * r(1)) * (to - from)) * pointsPerMinute
            var fruits: [Fruit] = []
            var fruitY = y + 5.5
            for j in 0..<size {
                let progress = total - Double(grown + j)
                let ripeness = progress > 0.97 ? 1 : clamp(progress)   // 計時差幾秒也算滿
                let radius = (4.7 - 0.22 * Double(j)) * (0.86 + 0.26 * r(j * 3 + 3))
                let lowest = max(bottom - radius, top)
                let isBudInReach = plant.isLive && progress > -2 && fruitY <= lowest
                if ripeness > 0.02 || isBudInReach {
                    let reach = size == 1 ? 8 : j % 2 == 1 ? 12.2 : 6.4
                    fruits.append(Fruit(x: side * (reach + (r(j * 3 + 2) - 0.5) * 1.6), y: min(fruitY, lowest),
                                        radius: radius, ripeness: ripeness))
                }
                fruitY += 4.6 + 2.6 * r(j * 3 + 5)
            }
            let hangsAt = min(y, bottom)
            if !fruits.isEmpty { trusses.append(Truss(x: stemX(hangsAt), y: hangsAt, fruits: fruits)) }
            grown += size
            if r(16) < 0.72 { side = -side }
            i += 1
        }
        return trusses
    }

    // MARK: - 固定的亂數

    /// 種子只看哪天、幾點幾分：正在跑的那段存成紀錄之後，長相不變。
    static func seed(for date: Date, calendar: Calendar) -> UInt32 {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let text = [c.year, c.month, c.day, c.hour, c.minute].map { String($0 ?? 0) }.joined(separator: "-")
        return text.utf8.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 }   // FNV-1a
    }

    /// 同樣的 (seed, i) 永遠得到同一個 0..<1
    static func random(_ seed: UInt32, _ i: Int) -> Double {
        var t = (seed ^ (UInt32(truncatingIfNeeded: i + 1) &* 0x9E37_79B1)) &* 0x85EB_CA6B
        t = (t ^ (t >> 13)) &* 0xC2B2_AE35
        return Double(t ^ (t >> 16)) / 4_294_967_296
    }

    /// 平滑的亂數：整數點之間慢慢過渡
    private static func wave(_ seed: UInt32, _ x: Double) -> Double {
        let i = Int(x.rounded(.down)), f = x - x.rounded(.down)
        let s = f * f * (3 - 2 * f)
        return random(seed, i) * (1 - s) + random(seed, i + 1) * s
    }

    private static func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
}
