// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import PalimpsestCore

/// Photo crop & rotate dialog working entirely in memory (ported from CropDialog.kt).
struct CropView: View {
    let initialImage: UIImage
    let onDone: (UIImage, CGRect) -> Void
    let onCancel: () -> Void

    @State private var image: UIImage
    @State private var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var busy = false
    @State private var activeDragOrigins: (startCrop: CGRect, startLoc: CGPoint)?

    init(image: UIImage, onDone: @escaping (UIImage, CGRect) -> Void, onCancel: @escaping () -> Void) {
        self.initialImage = image
        self.onDone = onDone
        self.onCancel = onCancel
        _image = State(initialValue: image)
    }

    private func turn(_ quarters: Int) {
        if busy { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let turned = ImagePrep.turned(image, quarterTurns: quarters)
            DispatchQueue.main.async {
                image = turned
                crop = CGRect(x: 0, y: 0, width: 1, height: 1)
                busy = false
            }
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .padding(12)
                    }
                    .accessibilityLabel("Cancel")
                    Spacer()
                }

                GeometryReader { geo in
                    let padding: CGFloat = 24
                    let availW = max(1, geo.size.width - padding * 2)
                    let availH = max(1, geo.size.height - padding * 2)
                    let scale = min(availW / max(1, image.size.width), availH / max(1, image.size.height))
                    let shownW = image.size.width * scale
                    let shownH = image.size.height * scale
                    let originX = (geo.size.width - shownW) / 2
                    let originY = (geo.size.height - shownH) / 2
                    let cropScreen = CGRect(
                        x: originX + crop.minX * shownW,
                        y: originY + crop.minY * shownH,
                        width: crop.width * shownW,
                        height: crop.height * shownH
                    )

                    Canvas { ctx, _ in
                        let imageRect = CGRect(x: originX, y: originY, width: shownW, height: shownH)
                        ctx.draw(Image(uiImage: image), in: imageRect)

                        // Shade outside crop
                        var shade = Path(imageRect)
                        shade.addRect(cropScreen)
                        ctx.fill(shade, with: .color(.black.opacity(0.6)), style: FillStyle(eoFill: true))

                        // Rule-of-thirds lines
                        for i in 1...2 {
                            let x = cropScreen.minX + cropScreen.width * CGFloat(i) / 3
                            let y = cropScreen.minY + cropScreen.height * CGFloat(i) / 3
                            var vert = Path()
                            vert.move(to: CGPoint(x: x, y: cropScreen.minY))
                            vert.addLine(to: CGPoint(x: x, y: cropScreen.maxY))
                            ctx.stroke(vert, with: .color(.white.opacity(0.5)), lineWidth: 1)

                            var horiz = Path()
                            horiz.move(to: CGPoint(x: cropScreen.minX, y: y))
                            horiz.addLine(to: CGPoint(x: cropScreen.maxX, y: y))
                            ctx.stroke(horiz, with: .color(.white.opacity(0.5)), lineWidth: 1)
                        }

                        // White border and corner marks
                        ctx.stroke(Path(cropScreen), with: .color(.white), lineWidth: 2)
                        let arm: CGFloat = 18
                        for (pt, sx, sy) in [
                            (CGPoint(x: cropScreen.minX, y: cropScreen.minY), 1.0, 1.0),
                            (CGPoint(x: cropScreen.maxX, y: cropScreen.minY), -1.0, 1.0),
                            (CGPoint(x: cropScreen.minX, y: cropScreen.maxY), 1.0, -1.0),
                            (CGPoint(x: cropScreen.maxX, y: cropScreen.maxY), -1.0, -1.0)
                        ] {
                            var p = Path()
                            p.move(to: CGPoint(x: pt.x + arm * sx, y: pt.y))
                            p.addLine(to: pt)
                            p.addLine(to: CGPoint(x: pt.x, y: pt.y + arm * sy))
                            ctx.stroke(p, with: .color(.white), lineWidth: 4)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if activeDragOrigins == nil {
                                    activeDragOrigins = (crop, value.startLocation)
                                }
                                guard let origin = activeDragOrigins else { return }
                                let dx = (value.location.x - origin.startLoc.x) / shownW
                                let dy = (value.location.y - origin.startLoc.y) / shownH
                                let c = origin.startCrop
                                let isInside = origin.startLoc.x >= cropScreen.minX && origin.startLoc.x <= cropScreen.maxX
                                    && origin.startLoc.y >= cropScreen.minY && origin.startLoc.y <= cropScreen.maxY
                                if isInside {
                                    let mx = min(max(dx, -c.minX), 1.0 - c.maxX)
                                    let my = min(max(dy, -c.minY), 1.0 - c.maxY)
                                    crop = c.offsetBy(dx: mx, dy: my)
                                } else {
                                    let minSize: CGFloat = 0.08
                                    var l = c.minX
                                    var t = c.minY
                                    var r = c.maxX
                                    var b = c.maxY
                                    if origin.startLoc.x < cropScreen.minX { l = min(max(l + dx, 0), r - minSize) }
                                    if origin.startLoc.x > cropScreen.maxX { r = min(max(r + dx, l + minSize), 1) }
                                    if origin.startLoc.y < cropScreen.minY { t = min(max(t + dy, 0), b - minSize) }
                                    if origin.startLoc.y > cropScreen.maxY { b = min(max(b + dy, t + minSize), 1) }
                                    crop = CGRect(x: l, y: t, width: r - l, height: b - t)
                                }
                            }
                            .onEnded { _ in
                                activeDragOrigins = nil
                            }
                    )
                }

                HStack {
                    HStack(spacing: 16) {
                        Button { turn(-1) } label: {
                            Image(systemName: "rotate.left")
                                .font(.title2)
                                .foregroundStyle(.white)
                                .padding(12)
                        }
                        .accessibilityLabel("Rotate left")

                        Button { turn(1) } label: {
                            Image(systemName: "rotate.right")
                                .font(.title2)
                                .foregroundStyle(.white)
                                .padding(12)
                        }
                        .accessibilityLabel("Rotate right")

                        Button {
                            crop = CGRect(x: 0, y: 0, width: 1, height: 1)
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.title2)
                                .foregroundStyle(.white)
                                .padding(12)
                        }
                        .accessibilityLabel("Reset")
                    }
                    Spacer()
                    Button {
                        onDone(image, crop)
                    } label: {
                        Text("Done")
                            .font(.headline)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                    .accessibilityIdentifier("crop_done_button")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .accessibilityIdentifier("crop_dialog")
    }
}
