import SwiftUI

// MARK: - 流式标签布局（热搜标签云）

struct FlowLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let childProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxUsedWidth: CGFloat = 0
        for sub in subviews {
            var size = sub.sizeThatFits(childProposal)
            if maxWidth.isFinite {
                size.width = min(size.width, maxWidth)
            }
            if x + size.width > maxWidth, x > 0 {
                maxUsedWidth = max(maxUsedWidth, x - spacing)
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        if x > 0 {
            maxUsedWidth = max(maxUsedWidth, x - spacing)
        }
        let resolvedWidth = maxWidth.isFinite ? maxWidth : maxUsedWidth
        return CGSize(width: resolvedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        let childProposal = ProposedViewSize(width: maxWidth > 0 ? maxWidth : nil, height: nil)
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for sub in subviews {
            var size = sub.sizeThatFits(childProposal)
            if maxWidth > 0 {
                size.width = min(size.width, maxWidth)
            }
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
