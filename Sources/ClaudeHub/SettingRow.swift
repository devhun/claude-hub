import SwiftUI

/// 설정 한 줄: 왼쪽에 제목과 그 설명, 오른쪽에 스위치·버튼.
/// 제목과 설명을 Form 에 따로 넣으면 사이에 구분선이 생겨 서로 다른 항목처럼 보인다
struct SettingRow<Detail: View, Control: View>: View {
    let title: String
    @ViewBuilder var detail: () -> Detail
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                detail()
            }
            Spacer(minLength: 0)
            control()
        }
    }
}

extension SettingRow where Detail == SettingNote {
    init(_ title: String, _ note: String, _ color: Color = .secondary, @ViewBuilder control: @escaping () -> Control) {
        self.init(title: title, detail: { SettingNote(note, color) }, control: control)
    }
}

/// 설정 설명 글
struct SettingNote: View {
    let text: String
    let color: Color
    init(_ text: String, _ color: Color = .secondary) { self.text = text; self.color = color }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(color)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 섹션 상자 아래에 두는 안내 (항목 하나가 아니라 섹션 전체에 대한 설명)
struct SettingFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View { SettingNote(text).frame(maxWidth: .infinity, alignment: .leading) }
}

/// 제목을 SettingRow 가 보여 줄 때 쓰는 스위치 (이름은 손쉬운 사용에서 읽는다)
struct SettingSwitch: View {
    let name: String
    @Binding var isOn: Bool
    init(_ name: String, isOn: Binding<Bool>) { self.name = name; _isOn = isOn }

    var body: some View { Toggle(name, isOn: $isOn).labelsHidden().toggleStyle(.switch) }
}
