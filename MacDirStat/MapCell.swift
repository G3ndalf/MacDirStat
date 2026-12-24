import SwiftUI

private struct TileOutline: Shape {
    let folder: Bool
    let group: Bool

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let r = min(9, min(w, h) * 0.10)
        if group { return Path(roundedRect: rect, cornerRadius: r) }
        var p = Path()
        p.move(to: CGPoint(x: 0, y: r))
        p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
        if folder {
            let tab = min(14, h * 0.105, w * 0.13)
            let end = min(w * 0.37, 92)
            p.addLine(to: CGPoint(x: end, y: 0))
            p.addCurve(to: CGPoint(x: end + tab * 1.65, y: tab),
                       control1: CGPoint(x: end + tab * 0.75, y: 0),
                       control2: CGPoint(x: end + tab * 0.9, y: tab))
            p.addLine(to: CGPoint(x: w - r, y: tab))
            p.addQuadCurve(to: CGPoint(x: w, y: tab + r), control: CGPoint(x: w, y: tab))
        } else {
            let fold = min(36, min(w, h) * 0.24)
            p.addLine(to: CGPoint(x: w - fold, y: 0))
            p.addLine(to: CGPoint(x: w, y: fold))
        }
        p.addLine(to: CGPoint(x: w, y: h - r))
        p.addQuadCurve(to: CGPoint(x: w - r, y: h), control: CGPoint(x: w, y: h))
        p.addLine(to: CGPoint(x: r, y: h))
        p.addQuadCurve(to: CGPoint(x: 0, y: h - r), control: CGPoint(x: 0, y: h))
        p.closeSubpath()
        return p
    }
}

struct MapCell: View {
    let title: String
    let entry: Entry
    let isGroup: Bool
    let total: Int64
    let color: Color
    let size: CGSize
    let active: Bool
    let warning: PathWarning?

    private var folder: Bool { entry.children != nil }
    private var document: Bool { !folder && !isGroup }
    private var kind: String { isGroup ? L("Группа", "Group") : (folder ? L("Папка", "Folder") : L("Файл", "File")) }
    private var large: Bool { size.width >= 148 && size.height >= 115 }
    private var symbol: String { isGroup ? "square.grid.2x2.fill" : (folder ? "folder.fill" : "doc.fill") }

    var body: some View {
        let shape = TileOutline(folder: folder, group: isGroup)
        let edge = min(size.width, size.height)
        let fold = min(36, edge * 0.24)
        let tab = min(14, size.height * 0.105, size.width * 0.13)
        ZStack(alignment: .topLeading) {
            if document {
                Color(nsColor: .textBackgroundColor)
                color.opacity(0.16)
                RoundedRectangle(cornerRadius: min(6, fold * 0.2))
                    .fill(color.opacity(0.76)).frame(width: fold + 5, height: fold + 5)
                    .offset(x: size.width - fold, y: -5)
            } else {
                LinearGradient(colors: [color, color.opacity(0.82)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if folder {
                    Color.white.opacity(0.24).frame(height: tab + min(6, edge * 0.055))
                }
            }
            content
                .padding(.horizontal, large ? 14 : 6)
                .padding(.top, (folder ? tab : 0) + (large ? 12 : 5))
                .padding(.bottom, large ? 13 : 5)
                .foregroundStyle(document ? Color.primary : Color.white)
        }
        .frame(width: size.width, height: size.height)
        .overlay(shape.stroke(active ? Color.primary.opacity(0.8) : (document ? color : .white.opacity(0.16)),
                              lineWidth: active ? 5 : 2))
        .clipShape(shape)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(kind), \(title), \(sizeText(entry.bytes)). \(warning?.message ?? "")")
    }

    @ViewBuilder private var content: some View {
        if large {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.title3)
                    Text(kind).font(.callout.weight(.semibold))
                    Spacer(minLength: 0)
                    if warning != nil { shield }
                }.padding(.trailing, document ? 24 : 0)
                Spacer(minLength: 0)
                Text(title).font(.system(size: 17, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 5) {
                    Text(sizeText(entry.bytes))
                    Spacer(minLength: 0)
                    Text(shareText(entry.bytes, of: total))
                }.font(.system(size: 13, weight: .medium, design: .rounded)).lineLimit(1).minimumScaleFactor(0.78)
            }
        } else if size.width >= 54 && size.height >= 32 {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if warning != nil { shield }
                    else if size.width > 82 { Image(systemName: symbol) }
                    Text(title).lineLimit(1).truncationMode(.middle)
                }.padding(.trailing, document ? min(22, size.width * 0.14) : 0)
                if size.height > 58 && size.width >= 70 {
                    Text(sizeText(entry.bytes)).lineLimit(1).fontWeight(.regular)
                }
            }.font(.system(size: 12, weight: .semibold))
        } else if warning != nil && size.width >= 27 && size.height >= 28 {
            shield
        }
    }

    private var shield: some View {
        Image(systemName: "exclamationmark.shield.fill")
            .font(.system(size: large ? 15 : 11, weight: .bold))
            .foregroundStyle(Color.black.opacity(0.86))
            .padding(large ? 4 : 2)
            .background(Color.yellow, in: Circle())
    }
}
