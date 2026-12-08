// MARK: - 扫一扫 / 校园扫码小组件（锁屏 accessoryCircular）
//
// 点击 → widgetURL(coursepet://scan[?target=xxx]) → App 进扫码全屏页。
// accessoryCircular iOS 16 起整体可点且尊重 widgetURL，无需 AppIntent。
//
// 为什么要区分 target：校园的三个服务（洗浴/洗衣/吹风）扫的是各自的二维码，
// 扫完要直接进对应流程，不该让用户扫完再选一次。target 让扫码器知道
// "这次是谁让我扫的"，据此跳过通用的"猜码归属"逻辑。
//
// 通用「扫一扫」保留不带 target 的版本 —— 扫快递条码、付款码这些仍走它。
import SwiftUI
import WidgetKit

// MARK: 通用扫一扫（不带 target）

struct CoursePetScanWidget: Widget {
    let kind: String = "CoursePetScan"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CoursePetTimelineProvider()) { _ in
            ScanWidgetIconView(
                colors: [Color.orange, Color(red: 0.98, green: 0.55, blue: 0.12)],
                systemImage: "qrcode.viewfinder"
            )
            .widgetURL(URL(string: "coursepet://scan"))
            .widgetBackground(Color.clear)
        }
        .configurationDisplayName("扫一扫")
        .description("锁屏一键打开扫码器：二维码/快递条码直达目标应用")
        .supportedFamilies([.accessoryCircular])
    }
}

// MARK: 校园洗浴（趣智）

struct CoursePetShowerWidget: Widget {
    let kind: String = "CoursePetShower"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CoursePetTimelineProvider()) { _ in
            ScanWidgetIconView(
                colors: [Color.cyan, Color(red: 0.20, green: 0.60, blue: 0.86)],
                systemImage: "shower.fill"
            )
            .widgetURL(URL(string: "coursepet://scan?target=shower"))
            .widgetBackground(Color.clear)
        }
        .configurationDisplayName("校园洗浴")
        .description("锁屏一键扫趣智洗浴设备，扫完直接进洗浴流程")
        .supportedFamilies([.accessoryCircular])
    }
}

// MARK: 校园洗衣（U净）

struct CoursePetWasherWidget: Widget {
    let kind: String = "CoursePetWasher"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CoursePetTimelineProvider()) { _ in
            ScanWidgetIconView(
                colors: [Color.blue, Color(red: 0.24, green: 0.42, blue: 0.90)],
                systemImage: "washer.fill"
            )
            .widgetURL(URL(string: "coursepet://scan?target=washer"))
            .widgetBackground(Color.clear)
        }
        .configurationDisplayName("校园洗衣")
        .description("锁屏一键扫 U净 洗衣机，扫完可查该楼层空机并下单")
        .supportedFamilies([.accessoryCircular])
    }
}

// MARK: 校园吹风（U净，BLE）

struct CoursePetHairdryerWidget: Widget {
    let kind: String = "CoursePetHairdryer"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CoursePetTimelineProvider()) { _ in
            ScanWidgetIconView(
                colors: [Color.mint, Color(red: 0.15, green: 0.70, blue: 0.60)],
                systemImage: "wind"
            )
            .widgetURL(URL(string: "coursepet://scan?target=hairdryer"))
            .widgetBackground(Color.clear)
        }
        .configurationDisplayName("校园吹风")
        .description("锁屏一键扫 U净 吹风机（需蓝牙连接）")
        .supportedFamilies([.accessoryCircular])
    }
}

// MARK: 公用图标

struct ScanWidgetIconView: View {
    var colors: [Color] = [Color.orange, Color(red: 0.98, green: 0.55, blue: 0.12)]
    var systemImage: String = "qrcode.viewfinder"

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: colors,
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: systemImage)
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(.white)
        }
    }
}
