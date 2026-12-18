import AppKit
import Vision
import CoreML
let g = CGContext(data: nil, width: 1120, height: 460, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
g.setFillColor(gray: 1, alpha: 1)
g.fill(CGRect(x:0,y:0,width:1120,height:460))
NSGraphicsContext.current = NSGraphicsContext(cgContext:g,flipped:false)
("Snapin Hello World 截图文字测试" as NSString).draw(at: CGPoint(x:50,y:250), withAttributes:[.font:NSFont.systemFont(ofSize:40), .foregroundColor:NSColor.black])
let image = g.makeImage()!
var buffer: CVPixelBuffer?
let options = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
CVPixelBufferCreate(nil,1120,460,kCVPixelFormatType_32BGRA,options,&buffer)
CVPixelBufferLockBaseAddress(buffer!,[])
let c = CGContext(data:CVPixelBufferGetBaseAddress(buffer!),width:1120,height:460,bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(buffer!),space: CGColorSpace(name: CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
c.draw(image,in:CGRect(x:0,y:0,width:1120,height:460))
CVPixelBufferUnlockBaseAddress(buffer!,[])
for revision in VNRecognizeTextRequest.supportedRevisions.reversed() {
    for cpu in [false,true] {
        for pixel in [true,false] {
            let r = VNRecognizeTextRequest()
            r.revision = revision
            r.recognitionLevel = .accurate
            r.recognitionLanguages = ["zh-Hans","zh-Hant","en-US"]
            r.usesLanguageCorrection = false
            r.minimumTextHeight = 0.003
            if cpu { r.usesCPUOnly = true }
            let handler = pixel ? VNImageRequestHandler(cvPixelBuffer:buffer!,options:[:]) : VNImageRequestHandler(cgImage:image,options:[:])
            do {
                try handler.perform([r])
                print(revision, cpu, pixel, r.results?.compactMap{$0.topCandidates(1).first?.string} ?? [])
            } catch { print(revision,cpu,pixel,error as NSError, (error as NSError).userInfo) }
        }
    }
}
