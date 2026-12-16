import SwiftUI
import StudioKit

extension Contact {
    var title: LocalizedStringKey {
        switch self {
        case .impact: "Impact"
        case .slide: "Slide"
        case .roll: "Roll"
        case .fracture: "Fracture"
        case .detent: "Detent"
        }
    }

    var tint: Color {
        switch self {
        case .impact: .purple
        case .slide: .teal
        case .roll: .blue
        case .fracture: .orange
        case .detent: .pink
        }
    }
}

/// The list provides keyboard and VoiceOver alternatives to dragging. Keep
/// the horizontal scale frozen until the gesture commits one frame change.
struct ContactTimeline: View {
    let items: [ContactSequence.Item]
    let review: ContactSequence.Review?
    @Binding var selected: UUID?
    let move: (UUID, Int, Int) -> Void
    @State private var moving: Block?
    private let rowHeight: CGFloat = 26

    private struct Block {
        let id: UUID
        let row: Int
        let kind: Contact
        let length: Int
        var frame: Int

        init(_ item: ContactSequence.Item, _ span: ContactSequence.Review.Span?) {
            let rate = Double(ContactSequence.rate)
            let time = item.event.time
            id = item.id
            frame = time.isFinite ? Int((max(0, min(60, time)) * rate).rounded()) : 0
            kind = item.event.kind
            row = Contact.allCases.firstIndex(of: kind) ?? 0
            if let duration = item.event.duration, (0.005...60).contains(duration) {
                length = Int((Float(duration) * Float(rate)).rounded())
            } else { length = span?.frames ?? 90 }
        }

        func rect(scale: Double, height: CGFloat) -> CGRect {
            CGRect(x: CGFloat(frame) * scale, y: CGFloat(row) * height + 4,
                   width: max(4, CGFloat(length) * scale), height: height - 8)
        }
    }

    var body: some View {
        let blocks = items.map { Block($0, review?.spans[$0.id]) }
        let end = min(ContactSequence.rate * 60, max(1500, blocks.map { $0.frame + $0.length }.max() ?? 0))
        let lanes = CGFloat(Contact.allCases.count) * rowHeight
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Contact.allCases, id: \.self) { kind in
                    HStack(spacing: 5) {
                        Circle().fill(kind.tint).frame(width: 7, height: 7)
                        Text(kind.title).font(.callout)
                    }.frame(height: rowHeight)
                }
            }.frame(width: 82, alignment: .leading)
            GeometryReader { area in
                let scale = max(1, area.size.width - 4) / CGFloat(end)
                VStack(spacing: 5) {
                    Canvas { context, size in
                        for row in [0, 2, 4] {
                            context.fill(Path(CGRect(x: 0, y: CGFloat(row)*rowHeight, width: size.width, height: rowHeight)),
                                         with: .color(.secondary.opacity(0.07)))
                        }
                        for i in 1...7 {
                            let x = CGFloat(i) * CGFloat(end) * scale / 8
                            context.fill(Path(CGRect(x: x, y: 0, width: 0.8, height: lanes)), with: .color(.secondary.opacity(0.25)))
                        }
                        for block in blocks where block.id != selected {
                            let rect = block.rect(scale: scale, height: rowHeight)
                            context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(block.kind.tint.opacity(0.68)))
                        }
                        if let item = moving ?? blocks.first(where: { $0.id == selected }) {
                            let rect = item.rect(scale: scale, height: rowHeight)
                            context.fill(Path(CGRect(x: rect.minX, y: 0, width: 1.5, height: lanes)), with: .color(.primary))
                            context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(item.kind.tint))
                            context.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(.primary), lineWidth: 1.5)
                            // A stack of coincident blocks would otherwise
                            // appear to be one long contact on this lane.
                            if moving == nil {
                                let count = blocks.count { $0.row == item.row && $0.frame == item.frame }
                                if count > 1 {
                                    let x = rect.minX > 49 ? rect.minX - 25 : rect.minX + 26
                                    let bubble = CGRect(x: x - 22, y: rect.midY - 9, width: 44, height: 18)
                                    context.fill(Path(roundedRect: bubble, cornerRadius: 9), with: .color(.black.opacity(0.82)))
                                    context.draw(Text(verbatim: "×\(count)").font(.caption.bold()).foregroundStyle(.white),
                                                 at: CGPoint(x: x, y: rect.midY))
                                }
                            }
                        }
                    }
                    .frame(height: lanes)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        guard let hit = blocks.reversed().first(where: {
                            $0.rect(scale: scale, height: rowHeight).insetBy(dx: -2, dy: -3).contains(value.startLocation)
                        }) else { return }
                        let initial = blocks.first { $0.id == selected &&
                            $0.rect(scale: scale, height: rowHeight).insetBy(dx: -2, dy: -3).contains(value.startLocation) } ?? hit
                        selected = initial.id
                        var changed = initial
                        let offset = Int((value.translation.width / scale).rounded())
                        changed.frame = min(ContactSequence.rate * 60 - initial.length, max(0, initial.frame + offset))
                        moving = changed
                    }.onEnded { value in
                        if let moving, abs(value.translation.width) > 1 {
                            move(moving.id, moving.frame, moving.length)
                        }
                        moving = nil
                    })
                    HStack {
                        Text(verbatim: "0 s")
                        Spacer()
                        if let item = moving {
                            Text(verbatim: String(format: "%.4f s", Double(item.frame) / Double(ContactSequence.rate)))
                        } else {
                            Text("Drag a bar to move a contact.").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(verbatim: String(format: "%.3f s", Double(end) / Double(ContactSequence.rate)))
                    }.font(.caption).monospacedDigit()
                }
            }
        }
        .frame(height: lanes + 21)
        .accessibilityHidden(true)
    }
}
