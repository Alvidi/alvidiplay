// Dibuja el logo: una nota musical con la «A» de AlvidiNote al lado, donde otras llevan las rayas de la lista.
// Uso: swift Tools/icono.swift carpeta.iconset
import AppKit

func P(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }

/// La «A», calcada de Logo.png de AlvidiNote (mismas coordenadas, con la y hacia abajo).
func letterA() -> NSBezierPath {
    let p = NSBezierPath()
    p.windingRule = .evenOdd
    p.move(to: P(642, 316)); p.line(to: P(705, 316)); p.line(to: P(852, 642))
    p.curve(to: P(912, 713), controlPoint1: P(872, 686), controlPoint2: P(886, 710))
    p.line(to: P(912, 739)); p.line(to: P(702, 739)); p.line(to: P(702, 713))
    p.curve(to: P(743, 675), controlPoint1: P(728, 712), controlPoint2: P(743, 697))
    p.curve(to: P(736, 646), controlPoint1: P(743, 666), controlPoint2: P(740, 656))
    p.line(to: P(723, 614)); p.line(to: P(572, 614)); p.line(to: P(560, 643))
    p.curve(to: P(598, 713), controlPoint1: P(545, 684), controlPoint2: P(562, 710))
    p.line(to: P(598, 739)); p.line(to: P(442, 739)); p.line(to: P(442, 713))
    p.curve(to: P(499, 660), controlPoint1: P(468, 711), controlPoint2: P(482, 698)); p.close()
    p.move(to: P(645, 421)); p.line(to: P(707, 574)); p.line(to: P(588, 574)); p.close()
    return p
}

func drawLogo() {
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.07, green: 0.15, blue: 0.34, alpha: 1),
               ending: NSColor(red: 0.02, green: 0.04, blue: 0.11, alpha: 1))!.draw(in: body, angle: 90)

    // La nota: corchete en bloque, palo y cabeza.
    let flag = NSBezierPath()
    flag.move(to: P(604, 272)); flag.line(to: P(806, 222)); flag.line(to: P(806, 352)); flag.line(to: P(604, 402)); flag.close()
    let stem = NSBezierPath(roundedRect: NSRect(x: 584, y: 262, width: 60, height: 490), xRadius: 20, yRadius: 20)
    let head = NSBezierPath(ovalIn: NSRect(x: -108, y: -86, width: 216, height: 172))
    var place = AffineTransform(translationByX: 540, byY: 742)
    place.rotate(byDegrees: -18)
    head.transform(using: place)

    let a = letterA()
    var fit = AffineTransform(translationByX: 366, byY: 448)
    fit.scale(0.76)
    fit.translate(x: -677, y: -527.5)
    a.transform(using: fit)

    // Todo con el mismo degradado azul: primero en una capa, para que las piezas se fundan en una sola.
    let c = NSGraphicsContext.current!.cgContext
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    NSColor.white.set()
    flag.lineJoinStyle = .round; flag.lineWidth = 40
    for p in [flag, stem, head, a] { p.fill() }
    flag.stroke()
    c.setBlendMode(.sourceIn)
    let colors = [NSColor(red: 0.42, green: 0.78, blue: 1, alpha: 1).cgColor, NSColor(red: 0.16, green: 0.50, blue: 1, alpha: 1).cgColor]
    c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!,
                         start: CGPoint(x: 200, y: 220), end: CGPoint(x: 780, y: 830), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.endTransparencyLayer()
}

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = size * scale
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform()
    t.translateX(by: 0, yBy: CGFloat(px))
    t.scaleX(by: CGFloat(px) / 1024, yBy: -CGFloat(px) / 1024)
    t.concat()
    drawLogo()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/" + name))
}
