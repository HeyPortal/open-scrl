import Foundation
import CoreGraphics
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
let dir = URL(fileURLWithPath:CommandLine.arguments[1])
for orientation in [1,6] {
 let color = CGColorSpace(name:CGColorSpace.sRGB)!
 let ctx = CGContext(data:nil,width:64,height:48,bitsPerComponent:8,bytesPerRow:256,space:color,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
 ctx.setFillColor(CGColor(red:0.85,green:0.85,blue:0.85,alpha:1));ctx.fill(CGRect(x:0,y:0,width:64,height:48))
 let md = CGImageMetadataCreateMutable()
 CGImageMetadataRegisterNamespaceForPrefix(md,"http://ns.apple.com/HDRGainMap/1.0/" as CFString,"HDRGainMap" as CFString,nil)
 CGImageMetadataSetValueWithPath(md,nil,"HDRGainMap:HDRGainMapVersion" as CFString,NSNumber(value:65536))
 var map = [UInt8](repeating:0,count:16*12)
 for y in 0..<12 { for x in 8..<16 { map[y*16+x] = 255 } }
 let aux:[String:Any] = [kCGImageAuxiliaryDataInfoData as String:Data(map), kCGImageAuxiliaryDataInfoDataDescription as String:["Width":16,"Height":12,"BytesPerRow":16,"PixelFormat":kCVPixelFormatType_OneComponent8],kCGImageAuxiliaryDataInfoMetadata as String:md]
 let dest = CGImageDestinationCreateWithURL(dir.appendingPathComponent("apple-gain-\(orientation).heic") as CFURL,UTType.heic.identifier as CFString,1,nil)!
 CGImageDestinationAddImage(dest,ctx.makeImage()!,[kCGImagePropertyOrientation:orientation,kCGImagePropertyMakerAppleDictionary:["33":1.0,"48":0.0]] as CFDictionary)
 CGImageDestinationAddAuxiliaryDataInfo(dest,kCGImageAuxiliaryDataTypeHDRGainMap,aux as CFDictionary)
 print("Written",orientation,CGImageDestinationFinalize(dest))
}
