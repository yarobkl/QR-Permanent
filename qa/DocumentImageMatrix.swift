import Foundation
import Darwin
import CoreFoundation
import CoreGraphics
import CoreText
import Vision
import ImageIO

@main
@MainActor
struct DocumentImageMatrix {
    typealias Category = CleanerSmartCategory
    static func image(_ lines: [String], angle: CGFloat = 0, contrast: CGFloat = 0, chat: Bool = false) -> CGImage {
        let w = 1200, h = 900
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.84, green: 0.87, blue: 0.91, alpha: 1)
        ctx.fill(CGRect(x:0,y:0,width:w,height:h))
        if lines.isEmpty {
            ctx.setFillColor(red:0.22,green:0.55,blue:0.83,alpha:1)
            ctx.fill(CGRect(x:0,y:0,width:w,height:h))
            ctx.setFillColor(red:0.20,green:0.47,blue:0.22,alpha:1)
            ctx.fill(CGRect(x:0,y:0,width:w,height:300))
            ctx.setFillColor(red:0.92,green:0.75,blue:0.25,alpha:1)
            ctx.fillEllipse(in:CGRect(x:850,y:570,width:110,height:110))
            return ctx.makeImage()!
        }
        ctx.translateBy(x:600,y:450);ctx.rotate(by:angle);ctx.translateBy(x:-600,y:-450)
        ctx.setFillColor(red:1,green:1,blue:1,alpha:1)
        ctx.fill(CGRect(x:58,y:35,width:1084,height:830))
        if chat {
            ctx.setFillColor(red:0.77,green:0.89,blue:0.98,alpha:1)
            ctx.fill(CGRect(x:120,y:450,width:950,height:220))
        }
        for (i,line) in lines.enumerated() {
            let font = CTFontCreateWithName((i == 0 ? "Helvetica-Bold" : "Helvetica") as CFString, i == 0 ? 50 : 40, nil)
            let attrs:[NSAttributedString.Key:Any] = [
                .init(rawValue:kCTFontAttributeName as String):font,
                .init(rawValue:kCTForegroundColorAttributeName as String):CGColor(gray:contrast,alpha:1)
            ]
            ctx.textPosition = CGPoint(x:120,y:CGFloat(760-i*95))
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string:line,attributes:attrs)),ctx)
        }
        return ctx.makeImage()!
    }
    static func main() async {
        let cases: [(String,CGImage,Set<Category>)] = [
            ("attestation_FR", image(["ATTESTATION DE RESPONSABILITÉ CIVILE","Référence dossier DEMO-01","Date : 1 janvier 2027","Signature fictive"]), [.documents]),
            ("formulaire_incline", image(["FORMULAIRE DE DEMANDE","Référence dossier DEMO-02","Nom : Démonstration","Signature fictive"],angle:0.10,contrast:0.40), [.documents]),
            ("lettre_EN", image(["OFFICIAL LETTER","Signed by employee","Reference DEMO-03","This is a fictional example."],angle:-0.025), [.documents]),
            ("ticket", image(["TICKET DE CAISSE","COMMERCE FICTIF","Total TTC 24,50 EUR","TVA 4,08 EUR"]), [.receipts]),
            ("chat_mention_attestation", image(["MESSAGE","Pense à apporter ton attestation demain."],chat:true), []),
            ("scene_non_textuelle",image([]), [])
        ]
        let filters:[(String,Set<Category>)] = [("documents",[.documents]),("receipts",[.receipts]),("combined",[.documents,.receipts])]
        var failures=0
        print("Native macOS Vision — synthetic raster fixtures, not iPhone/PhotoKit or Apple Intelligence.")
        print("filter | fixture | expected | matched | status | elapsed seconds")
        for (name,requested) in filters {
            for (label,raster,expected) in cases {
                let t=Date()
                let result = await CleanerSmartClassifier.classify(image:raster,requested:requested,preferAppleIntelligence:false)
                let want = expected.intersection(requested)
                let status = !result.scanSucceeded ? "UNVERIFIED" : result.categories == want ? "PASS" : "MISMATCH"
                if status != "PASS" { failures += 1 }
                print("\(name) | \(label) | \(want.map(\.rawValue).sorted()) | \(result.categories.map(\.rawValue).sorted()) | \(status) | \(String(format:"%.2f",Date().timeIntervalSince(t)))")
            }
        }
        print("Matrix: \(cases.count * filters.count - failures)/\(cases.count * filters.count) verified expectation matches")
        if failures > 0 { Darwin.exit(1) }
    }
}