import SwiftUI

/// What to save, asked in a bottom panel before photos come off the card: Quick (the camera's
/// smaller JPEG, for sharing), the full-size JPEG, or the RAW (the slowest). Each shows how much it
/// is and about how long it will take at the speed this camera last managed; one that can't be used
/// says why. The last choice is ringed, so saving the same way again is one tap.
struct SaveChoices: View {
    @Environment(CameraModel.self) private var camera
    let images: [CameraImage]
    let onChoose: (SavePlan) -> Void
    @AppStorage("saveKind") private var lastKind = SaveKind.quick.rawValue

    var body: some View {
        VStack(spacing: 10) {
            ForEach(SaveKind.allCases) { kind in
                let plan = camera.planSave(images, as: kind)
                Button {
                    lastKind = kind.rawValue
                    onChoose(plan)
                } label: {
                    row(plan, last: kind.rawValue == lastKind)
                }
                .buttonStyle(.plain)
                .disabled(!plan.available)
                .accessibilityHint(plan.note ?? "")
            }
            if camera.measuredTransferRate == nil && camera.rememberedTransferRate == nil {
                Text("Times are a guess until the first save shows how fast this camera is.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }

    private func row(_ plan: SavePlan, last: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(plan.kind.title).font(.num(24)).foregroundStyle(Theme.text)
                Text(plan.kind.purpose).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                if let note = plan.note {
                    Text(note).font(.system(size: 12)).foregroundStyle(plan.available ? Theme.accent : Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if plan.available {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(plan.bytes.map { (plan.kind == .quick ? "~" : "") + CameraModel.sizeText($0) } ?? "\(plan.items.count) files")
                        .font(.num(20)).foregroundStyle(Theme.text)
                    if let time = camera.estimatedTime(for: plan) {
                        Text(time).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    }
                }
                .multilineTextAlignment(.trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(last && plan.available ? Theme.accent : Theme.outline, lineWidth: last && plan.available ? 1.5 : 1))
        .opacity(plan.available ? 1 : 0.5)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(last ? .isSelected : [])
    }
}
