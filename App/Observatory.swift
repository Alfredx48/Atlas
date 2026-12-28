import SwiftUI

struct OrbitBanner: View {
    let caption: String
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(caption.uppercased()).font(.caption.bold()).tracking(2).foregroundStyle(Color.amber)
            Text(title).font(.largeTitle.bold())
            Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.85))
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(24)
        .background {
            ZStack {
                LinearGradient(colors: [Color.ink, Color(red: 0.06, green: 0.25, blue: 0.3)], startPoint: .leading, endPoint: .bottomTrailing)
                Canvas { ctx, size in
                    let x = size.width * 0.94, y = size.height * 0.26
                    for i in 1...5 {
                        let r = CGFloat(i) * 27
                        ctx.stroke(Path(ellipseIn: CGRect(x:x-r,y:y-r,width:r*2,height:r*2)), with:.color(.mint.opacity(0.24)),lineWidth:1)
                    }
                    ctx.fill(Path(ellipseIn: CGRect(x:size.width-20,y:20,width:8,height:8)),with:.color(.mint))
                }.accessibilityHidden(true)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 28))
        .accessibilityElement(children: .combine)
    }
}

struct Portal: View {
    let icon: String
    let title: String
    let detail: String
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.title2).foregroundStyle(Color.amber)
                    .frame(width: 48,height: 48).background(Color.amber.opacity(0.1),in: Circle())
                VStack(alignment: .leading,spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }.padding(16).background(Color.ink,in: RoundedRectangle(cornerRadius: 22)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children: .combine)
    }
}
