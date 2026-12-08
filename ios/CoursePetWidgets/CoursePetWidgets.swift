// MARK: - 小组件 Bundle
//
// 锁屏可放四类圆形小组件（iOS 16 accessoryCircular）：
//   · 扫一扫       通用扫码（二维码/快递条码）
//   · 校园洗浴     扫趣智洗浴设备 → 直接进洗浴流程
//   · 校园洗衣     扫 U净 洗衣机 → 查空机 / 下单
//   · 校园吹风     扫 U净 吹风机（需蓝牙）
// 洗浴/洗衣/吹风都通过 coursepet://scan?target=xxx 把意图带进 App，
// 扫完不跳第三方 App，直接进对应流程页。
import WidgetKit
import SwiftUI

@main
struct CoursePetWidgets: WidgetBundle {
    var body: some Widget {
        CoursePetSmallWidget()
        CoursePetMediumWidget()
        CoursePetLargeWidget()
        CoursePetScanWidget()
        CoursePetShowerWidget()
        CoursePetWasherWidget()
        CoursePetHairdryerWidget()
        CoursePetAlipayPayWidget()
        CoursePetWechatPayWidget()
    }
}
