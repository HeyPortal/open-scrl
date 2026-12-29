import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Metal
import simd

/// Direct Metal live compositor for plain opaque photo/video slides and refined seam blends.
/// Bypasses Core Image graph compilation during drags, resizes, and blended video playback,
/// writing directly into GPUI's NV12 `CVPixelBuffer`. Falls back to `GPUSceneRenderer` for
/// unsupported layer features (rotation, custom masks, shadows, borders, glow, light leaks, subjects, etc.).
final class LiveMetal {
    static let shared = LiveMetal()

    enum MediaInput {
        case photo(CGImage)
        case video(CVPixelBuffer)
    }

    private struct SolidParams {
        var color: SIMD4<Float>
        var size: SIMD2<UInt32>
    }

    private struct LayerParams {
        var frame: SIMD4<Float>
        var media: SIMD4<Float>
        var clip: SIMD4<UInt32>
        var opacity: Float
        var isVideo: UInt32
        var ycbcrToRGB: simd_float4x4
    }

    private struct SeamParams {
        var frame: SIMD4<Float>
        var media: SIMD4<Float>
        var overlapPx: SIMD4<UInt32>
        var bounds: SIMD4<Float>
        var size: SIMD4<Float>
        var seam: SIMD4<Float>
        var prepare: SIMD4<Float>
        var bands: SIMD4<Float>
        var style: SIMD4<Float>
        var unit: SIMD2<Float>
        var shape: SIMD4<Float>
        var extra: SIMD4<Float>
        var clip: SIMD4<UInt32>
        var levelScale01: SIMD4<Float>
        var levelScale23: SIMD4<Float>
        var levelScale45: SIMD4<Float>
        var isVideo: UInt32
        var ycbcrToRGB: simd_float4x4
    }

    private struct ExposureParams {
        var frame: SIMD4<Float>
        var media: SIMD4<Float>
        var clip: SIMD4<UInt32>
        var bounds: SIMD4<Float>
        var look: SIMD4<Float>
        var fade: Float
        var isVideo: UInt32
        var ycbcrToRGB: simd_float4x4
    }

    private struct BlurParams {
        var srcSize: SIMD2<UInt32>
        var dstSize: SIMD2<UInt32>
        var srcScale: SIMD2<Float>
        var invTexSize: SIMD2<Float>
        var radius: Int32
        var horizontal: UInt32
        var pairCount: UInt32
        var centerWeight: Float
        var pairs: (
            SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>,
            SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>,
            SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>
        )
        var weights: (
            Float, Float, Float, Float, Float,
            Float, Float, Float, Float, Float,
            Float, Float, Float, Float, Float,
            Float, Float, Float, Float, Float,
            Float, Float, Float, Float, Float
        )

        static func downsample(srcSize: SIMD2<UInt32>, dstSize: SIMD2<UInt32>, srcScale: SIMD2<Float>) -> BlurParams {
            let z2 = SIMD2<Float>(0, 0)
            return BlurParams(
                srcSize: srcSize, dstSize: dstSize, srcScale: srcScale, invTexSize: z2,
                radius: 0, horizontal: 0, pairCount: 0, centerWeight: 0,
                pairs: (z2, z2, z2, z2, z2, z2, z2, z2, z2, z2, z2, z2),
                weights: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            )
        }

        static func blur1D(srcSize: SIMD2<UInt32>, texSize: SIMD2<Int>, sigma: Double, radius: Int32, horizontal: Bool) -> BlurParams {
            let r = min(24, max(1, Int(radius)))
            let inv2s2 = 0.5 / (sigma * sigma)
            let z2 = SIMD2<Float>(0, 0)
            var out = BlurParams(
                srcSize: srcSize,
                dstSize: srcSize,
                srcScale: SIMD2<Float>(1, 1),
                invTexSize: SIMD2<Float>(1.0 / Float(texSize.x), 1.0 / Float(texSize.y)),
                radius: Int32(r),
                horizontal: horizontal ? 1 : 0,
                pairCount: 0,
                centerWeight: 0,
                pairs: (z2, z2, z2, z2, z2, z2, z2, z2, z2, z2, z2, z2),
                weights: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            )
            var wsum = 1.0
            var centerW: Float = 1.0
            var pCount = 0
            withUnsafeMutableBytes(of: &out.weights) { wRaw in
                let wPtr = wRaw.bindMemory(to: Float.self)
                wPtr[0] = 1.0
                for k in 1...r {
                    let w = exp(-Double(k * k) * inv2s2)
                    wPtr[k] = Float(w)
                    wsum += 2.0 * w
                }
                let invSum = Float(1.0 / wsum)
                for k in 0...r { wPtr[k] *= invSum }
                centerW = wPtr[0]
                withUnsafeMutableBytes(of: &out.pairs) { pRaw in
                    let pPtr = pRaw.bindMemory(to: SIMD2<Float>.self)
                    var k = 1
                    while k <= r {
                        if k + 1 <= r {
                            let w1 = wPtr[k], w2 = wPtr[k + 1]
                            let wt = w1 + w2
                            pPtr[pCount] = SIMD2<Float>(Float(k) + w2 / wt, wt)
                            k += 2
                        } else {
                            pPtr[pCount] = SIMD2<Float>(Float(k), wPtr[k])
                            k += 1
                        }
                        pCount += 1
                    }
                }
            }
            out.centerWeight = centerW
            out.pairCount = UInt32(pCount)
            return out
        }
    }

    private struct VideoConvertParams {
        var dstSize: SIMD2<UInt32>
        var orientation: UInt32
        var isVideo: UInt32
        var ycbcrToRGB: simd_float4x4
    }

    private final class PhotoKey: NSObject {
        let id: ObjectIdentifier
        // Retains the CGImage so recycled pointers cannot hit stale textures.
        let image: CGImage
        init(_ image: CGImage) { self.id = ObjectIdentifier(image); self.image = image }
        override var hash: Int { id.hashValue }
        override func isEqual(_ other: Any?) -> Bool { (other as? PhotoKey)?.id == id }
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let fillSolid: MTLComputePipelineState
    private let drawLayer: MTLComputePipelineState
    private let seamDifference: MTLComputePipelineState
    private let downsample2x: MTLComputePipelineState
    private let blur1D: MTLComputePipelineState
    private let seamComposite: MTLComputePipelineState
    private let exposure: MTLComputePipelineState
    private let toNV12: MTLComputePipelineState
    private let videoToNV12: MTLComputePipelineState
    private let dummyTexture: MTLTexture
    private let plainColors: MTLTexture
    private var colorTables: [(space: CGColorSpace, table: MTLTexture)] = []
    private let textureCache: CVMetalTextureCache
    private let converter: CIContext

    private let lock = NSLock()
    private let photoTextures: NSCache<PhotoKey, MTLTexture> = {
        let cache = NSCache<PhotoKey, MTLTexture>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private var canvasTex: MTLTexture?
    private var diffTex: MTLTexture?
    private var blurTmp: MTLTexture?
    private var blurDown: MTLTexture?
    private var blurOut: [MTLTexture?] = Array(repeating: nil, count: 6)
    private var scratchBuf: MTLBuffer?
    private var scratchOffset = 0

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        // An external OPENSCRL_METALLIB (e.g. the original Mac app's) lacks LiveSeam.metal;
        // fall back to the bundled metallib when the override does not contain the live shaders.
        let candidates = [
            ProcessInfo.processInfo.environment["OPENSCRL_METALLIB"].map { URL(fileURLWithPath: $0) },
            Bundle.main.url(forResource: "default", withExtension: "metallib"),
        ].compactMap { $0 }
        guard let library = candidates.lazy
            .compactMap({ try? device.makeLibrary(URL: $0) })
            .first(where: { $0.makeFunction(name: "liveFillSolid") != nil }) else { return nil }
        func pipeline(_ name: String) -> MTLComputePipelineState? {
            guard let fn = library.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: fn)
        }
        guard let fillSolid = pipeline("liveFillSolid"),
              let drawLayer = pipeline("liveDrawLayer"),
              let seamDifference = pipeline("liveSeamDifference"),
              let downsample2x = pipeline("liveDownsample2x"),
              let blur1D = pipeline("liveBlur1D"),
              let seamComposite = pipeline("liveSeamComposite"),
              let exposure = pipeline("liveExposure"),
              let toNV12 = pipeline("liveToNV12"),
              let videoToNV12 = pipeline("liveVideoToNV12") else { return nil }

        let dummyDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        dummyDesc.usage = .shaderRead
        guard let dummyTexture = device.makeTexture(descriptor: dummyDesc) else { return nil }
        let plainDesc = MTLTextureDescriptor()
        (plainDesc.textureType, plainDesc.pixelFormat, plainDesc.usage) = (.type3D, .rgba16Float, .shaderRead)
        guard let plainColors = device.makeTexture(descriptor: plainDesc) else { return nil }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess,
              let textureCache = cache else { return nil }

        self.device = device
        self.queue = queue
        self.fillSolid = fillSolid
        self.drawLayer = drawLayer
        self.seamDifference = seamDifference
        self.downsample2x = downsample2x
        self.blur1D = blur1D
        self.seamComposite = seamComposite
        self.exposure = exposure
        self.toNV12 = toNV12
        self.videoToNV12 = videoToNV12
        self.dummyTexture = dummyTexture
        self.plainColors = plainColors
        self.textureCache = textureCache
        converter = CIContext(mtlCommandQueue: queue, options: [
            .workingColorSpace: HexColor.srgb, .outputColorSpace: HexColor.srgb, .cacheIntermediates: false,
        ])
    }

    func clearCaches() {
        lock.withLock {
            photoTextures.removeAllObjects()
            canvasTex = nil
            diffTex = nil
            blurTmp = nil
            blurDown = nil
            blurOut = Array(repeating: nil, count: 6)
            CVMetalTextureCacheFlush(textureCache, 0)
        }
    }

    /// Checks whether this slide can be rendered with the direct Metal live path.
    static func canRender(_ project: Project, slideIndex: Int) -> Bool {
        guard project.slides.indices.contains(slideIndex) else { return false }
        let slide = project.slides[slideIndex]
        guard case .solid = slide.background else { return false }
        let viewport = project.viewport(ofSlide: slideIndex)
        let assets = project.assetsByID
        var lastDrawnID: String?
        var lower: [String: SceneItem] = [:]
        var hasContent = false
        for item in project.scene(intersecting: viewport) {
            let layer = item.layer
            guard layer.visible, layer.width > 0, layer.height > 0 else { continue }
            guard let props = layer.image,
                  let id = props.assetID, let asset = assets[id],
                  asset.mediaKind == .image || asset.mediaKind == .video else { return false }
            if abs(layer.rotation.truncatingRemainder(dividingBy: 360)) > 0.001 { return false }
            if props.mask != .rect || props.cornerRadius > 0.001 || props.strokeWidth > 0.001 { return false }
            if let sh = layer.shadow, sh.opacity > 0.001, !HexColor.isTransparent(sh.color) { return false }
            if layer.opacity < 0.999 { return false }
            if let blend = props.seamBlend?.sanitized, lower[blend.targetLayerID] != nil {
                if !blend.isRefined || lastDrawnID != blend.targetLayerID { return false }
                if blend.isExposure {
                    // Showing a photo only inside or outside a subject takes the app's renderer.
                    if blend.exposureArea != .everywhere { return false }
                    hasContent = true
                    lower[layer.id] = item
                    lastDrawnID = layer.id
                    continue
                }
                if blend.edgeStyle == .glow || blend.edgeStyle == .leak { return false }
                if blend.luminosity != 0 { return false }
                if blend.protectSubjects, blend.analysis?.hasSubjects == true { return false }
            }
            hasContent = true
            lower[layer.id] = item
            if layer.opacity > 0 { lastDrawnID = layer.id }
        }
        return hasContent
    }

    /// Renders `project`'s `slideIndex` directly into the full-range NV12 `output` buffer.
    /// Returns `nil` if any input requires the Core Image fallback (e.g. non-opaque photo or missing media).
    func render(
        _ project: Project,
        slideIndex: Int,
        width: Int,
        height: Int,
        inputs: [String: MediaInput],
        output: CVPixelBuffer
    ) -> Bool {
        guard case .solid(let hex) = project.slides[slideIndex].background else { return false }
        let viewport = project.viewport(ofSlide: slideIndex)
        let scale = Double(height) / project.format.height
        let assets = project.assetsByID
        let items = project.scene(intersecting: viewport).filter { $0.layer.visible && $0.layer.width > 0 && $0.layer.height > 0 }

        // Check that every layer has an opaque input ready.
        for item in items {
            guard let asset = assets.placed(item.layer.image), let input = inputs[asset.renderKey] else { return false }
            if case .photo(let cg) = input {
                let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(cg.alphaInfo)
                if !opaque { return false }
            }
        }

        return lock.withLock {
            guard let canvas = ensureTexture(&canvasTex, width: width, height: height, exact: true,
                                             format: .rgba8Unorm, usage: [.shaderRead, .shaderWrite]),
                  let cmdBuf = queue.makeCommandBuffer(),
                  let enc = cmdBuf.makeComputeCommandEncoder() else { return false }

            scratchOffset = 0
            var retainedCVTextures: [CVMetalTexture] = []

            // 1. Fill slide background (composited over white for translucent solid colors, matching Render.swift).
            let bgComp = HexColor.components(hex) ?? (1, 1, 1, 1)
            let a = Float(clamp(bgComp.a, 0, 1))
            let bgColor = SIMD4<Float>(
                Float(bgComp.r) * a + (1 - a),
                Float(bgComp.g) * a + (1 - a),
                Float(bgComp.b) * a + (1 - a),
                1
            )
            var solidP = SolidParams(color: bgColor, size: SIMD2(UInt32(width), UInt32(height)))
            enc.setComputePipelineState(fillSolid)
            enc.setTexture(canvas, index: 0)
            enc.setBytes(&solidP, length: MemoryLayout<SolidParams>.stride, index: 0)
            dispatch2D(enc, pipeline: fillSolid, width: width, height: height)

            // 2. Draw layers bottom-to-top.
            var lower: [String: SceneItem] = [:]
            for item in items {
                let layer = item.layer
                guard let props = layer.image,
                      let asset = assets.placed(props), let input = inputs[asset.renderKey] else { return false }

                let bound = bindMedia(input, retained: &retainedCVTextures)
                guard let bound else { return false }

                let lx = (item.origin.x - viewport.minX) * scale
                let ly = (item.origin.y - viewport.minY) * scale
                let lw = layer.width * scale
                let lh = layer.height * scale
                let media = Geometry.mediaRect(mediaSize: asset.pixelSize, box: layer.frame.size, image: props)
                let frameVec = SIMD4<Float>(Float(lx), Float(ly), Float(lw), Float(lh))
                let mediaVec = SIMD4<Float>(
                    Float(lx + media.minX * scale), Float(ly + media.minY * scale),
                    Float(media.width * scale), Float(media.height * scale)
                )

                let cx0 = max(0, Int(floor(lx)))
                let cy0 = max(0, Int(floor(ly)))
                let cx1 = min(width, Int(ceil(lx + lw)))
                let cy1 = min(height, Int(ceil(ly + lh)))
                guard cx1 > cx0, cy1 > cy0 else {
                    lower[layer.id] = item
                    continue
                }
                let clipVec = SIMD4<UInt32>(UInt32(cx0), UInt32(cy0), UInt32(cx1), UInt32(cy1))

                // Check for active seam blend with target.
                if let blend = props.seamBlend?.sanitized, let target = lower[blend.targetLayerID] {
                    let tx = (target.origin.x - viewport.minX) * scale
                    let ty = (target.origin.y - viewport.minY) * scale
                    let tw = target.layer.width * scale
                    let th = target.layer.height * scale

                    let ox0f = max(lx, tx), oy0f = max(ly, ty)
                    let ox1f = min(lx + lw, tx + tw), oy1f = min(ly + lh, ty + th)
                    if ox1f - ox0f >= 2, oy1f - oy0f >= 2 {
                        let ox0 = max(0, Int(floor(ox0f)))
                        let oy0 = max(0, Int(floor(oy0f)))
                        let ox1 = min(width, Int(ceil(ox1f)))
                        let oy1 = min(height, Int(ceil(oy1f)))
                        let ow = ox1 - ox0, oh = oy1 - oy0

                        if ow > 0, oh > 0 {
                            let boundsVec = SIMD4<Float>(Float(ox0f - lx), Float(oy0f - ly),
                                                         Float(ox1f - ox0f), Float(oy1f - oy0f))
                            if blend.isExposure {
                                var params = ExposureParams(
                                    frame: frameVec, media: mediaVec, clip: clipVec, bounds: boundsVec,
                                    look: SIMD4(Float(blend.exposureMode.index), Float(blend.exposureMix),
                                                Float(blend.exposureContrast), Float(blend.exposureColor)),
                                    fade: Float(blend.exposureFade), isVideo: bound.isVideo ? 1 : 0, ycbcrToRGB: bound.ycbcrToRGB)
                                enc.setComputePipelineState(exposure)
                                enc.setTexture(canvas, index: 0)
                                enc.setTexture(bound.rgba, index: 1)
                                enc.setTexture(bound.y, index: 2)
                                enc.setTexture(bound.cbcr, index: 3)
                                enc.setTexture(bound.colors, index: 14)
                                enc.setBytes(&params, length: MemoryLayout<ExposureParams>.stride, index: 0)
                                dispatch2D(enc, pipeline: exposure, width: cx1 - cx0, height: cy1 - cy0)
                                lower[layer.id] = item
                                continue
                            }
                            guard encodeSeamBlend(
                                enc: enc, canvas: canvas, bound: bound, item: item, target: target,
                                blend: blend, scale: scale, frameVec: frameVec, mediaVec: mediaVec,
                                clipVec: clipVec, overlapPx: SIMD4(UInt32(ox0), UInt32(oy0), UInt32(ow), UInt32(oh)),
                                boundsVec: boundsVec
                            ) else { return false }
                            lower[layer.id] = item
                            continue
                        }
                    }
                }

                // Plain layer draw (no active overlap).
                var layerP = LayerParams(
                    frame: frameVec, media: mediaVec, clip: clipVec,
                    opacity: Float(layer.opacity), isVideo: bound.isVideo ? 1 : 0,
                    ycbcrToRGB: bound.ycbcrToRGB
                )
                enc.setComputePipelineState(drawLayer)
                enc.setTexture(canvas, index: 0)
                enc.setTexture(bound.rgba, index: 1)
                enc.setTexture(bound.y, index: 2)
                enc.setTexture(bound.cbcr, index: 3)
                enc.setTexture(bound.colors, index: 14)
                enc.setBytes(&layerP, length: MemoryLayout<LayerParams>.stride, index: 0)
                dispatch2D(enc, pipeline: drawLayer, width: cx1 - cx0, height: cy1 - cy0)
                lower[layer.id] = item
            }

            // 3. Convert RGBA16F canvasTex directly into output NV12 CVPixelBuffer.
            guard let outY = cvTexture(output, plane: 0, format: .r8Unorm, width: width, height: height, retained: &retainedCVTextures),
                  let outCbCr = cvTexture(output, plane: 1, format: .rg8Unorm, width: width / 2, height: height / 2, retained: &retainedCVTextures) else {
                enc.endEncoding()
                return false
            }
            enc.setComputePipelineState(toNV12)
            enc.setTexture(canvas, index: 0)
            enc.setTexture(outY, index: 1)
            enc.setTexture(outCbCr, index: 2)
            dispatch2D(enc, pipeline: toNV12, width: (width + 1) / 2, height: (height + 1) / 2)

            enc.endEncoding()
            cmdBuf.commit()
            cmdBuf.waitUntilCompleted()
            _ = retainedCVTextures
            return cmdBuf.status == .completed
        }
    }

    /// Converts one decoded video frame (with color-matrix and orientation correction) directly
    /// into GPUI's full-range BT.601 NV12 pixel buffer, without touching the scene compositor.
    func convertVideo(_ src: CVPixelBuffer, orientation: CGImagePropertyOrientation,
                      output: CVPixelBuffer) -> Bool {
        let width = CVPixelBufferGetWidth(output), height = CVPixelBufferGetHeight(output)
        guard width > 0, height > 0 else { return false }
        return lock.withLock {
            var retained: [CVMetalTexture] = []
            guard let bound = bindMedia(.video(src), retained: &retained),
                  let outY = cvTexture(output, plane: 0, format: .r8Unorm, width: width, height: height, retained: &retained),
                  let outCbCr = cvTexture(output, plane: 1, format: .rg8Unorm, width: width / 2, height: height / 2, retained: &retained),
                  let cmdBuf = queue.makeCommandBuffer(),
                  let enc = cmdBuf.makeComputeCommandEncoder() else { return false }
            var params = VideoConvertParams(
                dstSize: SIMD2(UInt32(width), UInt32(height)),
                orientation: orientation.rawValue,
                isVideo: bound.isVideo ? 1 : 0,
                ycbcrToRGB: bound.ycbcrToRGB
            )
            enc.setComputePipelineState(videoToNV12)
            enc.setTexture(bound.rgba, index: 0)
            enc.setTexture(bound.y, index: 1)
            enc.setTexture(bound.cbcr, index: 2)
            enc.setTexture(bound.colors, index: 14)
            enc.setTexture(outY, index: 3)
            enc.setTexture(outCbCr, index: 4)
            enc.setBytes(&params, length: MemoryLayout<VideoConvertParams>.stride, index: 0)
            dispatch2D(enc, pipeline: videoToNV12, width: (width + 1) / 2, height: (height + 1) / 2)
            enc.endEncoding()
            cmdBuf.commit()
            cmdBuf.waitUntilCompleted()
            _ = retained
            return cmdBuf.status == .completed
        }
    }

    private struct BoundMedia {
        let isVideo: Bool
        let rgba: MTLTexture
        let y: MTLTexture
        let cbcr: MTLTexture
        /// Turns a movie's colors into sRGB.
        let colors: MTLTexture
        let ycbcrToRGB: simd_float4x4
    }

    private func bindMedia(_ input: MediaInput, retained: inout [CVMetalTexture]) -> BoundMedia? {
        switch input {
        case .photo(let cg):
            guard let tex = photoTexture(cg) else { return nil }
            return BoundMedia(isVideo: false, rgba: tex, y: dummyTexture, cbcr: dummyTexture, colors: plainColors, ycbcrToRGB: matrix_identity_float4x4)
        case .video(let buf):
            let fmt = CVPixelBufferGetPixelFormatType(buf)
            if fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange {
                guard let matrix = Self.ycbcrMatrix(for: buf, format: fmt), let colors = colorTable(buf) else { return nil }
                let yw = CVPixelBufferGetWidthOfPlane(buf, 0), yh = CVPixelBufferGetHeightOfPlane(buf, 0)
                let cw = CVPixelBufferGetWidthOfPlane(buf, 1), ch = CVPixelBufferGetHeightOfPlane(buf, 1)
                guard let yTex = cvTexture(buf, plane: 0, format: .r8Unorm, width: yw, height: yh, retained: &retained),
                      let cbcrTex = cvTexture(buf, plane: 1, format: .rg8Unorm, width: cw, height: ch, retained: &retained) else { return nil }
                return BoundMedia(isVideo: true, rgba: dummyTexture, y: yTex, cbcr: cbcrTex, colors: colors, ycbcrToRGB: matrix)
            }
            return nil
        }
    }

    /// Movies have their own color spaces, usually BT.709. Asking Core Image what each color becomes
    /// in sRGB keeps a moving slide the same as its export. HDR needs tone mapping, so it isn't
    /// drawn here.
    private func colorTable(_ buffer: CVPixelBuffer) -> MTLTexture? {
        let space = CVImageBufferGetColorSpace(buffer)?.takeUnretainedValue() ?? CIImage(cvPixelBuffer: buffer).colorSpace
        guard let space, !CGColorSpaceUsesITUR_2100TF(space) else { return nil }
        if let made = colorTables.first(where: { CFEqual($0.space, space) }) { return made.table }
        let n = 48
        var grid = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let at = ((b * n + g) * n + r) * 4
            (grid[at], grid[at + 1], grid[at + 2]) = (Float(r) / Float(n - 1), Float(g) / Float(n - 1), Float(b) / Float(n - 1))
        } } }
        let source = CIImage(bitmapData: grid.withUnsafeBytes { Data($0) }, bytesPerRow: n * 16,
                             size: CGSize(width: n, height: n * n), format: .RGBAf, colorSpace: space)
        let desc = MTLTextureDescriptor()
        (desc.textureType, desc.pixelFormat, desc.usage) = (.type3D, .rgba16Float, .shaderRead)
        (desc.width, desc.height, desc.depth) = (n, n, n)
        guard let table = device.makeTexture(descriptor: desc) else { return nil }
        var half = [UInt16](repeating: 0, count: n * n * n * 4)
        half.withUnsafeMutableBytes { buf in
            converter.render(source, toBitmap: buf.baseAddress!, rowBytes: n * 8,
                             bounds: CGRect(x: 0, y: 0, width: n, height: n * n), format: .RGBAh, colorSpace: HexColor.srgb)
            table.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0,
                          withBytes: buf.baseAddress!, bytesPerRow: n * 8, bytesPerImage: n * n * 8)
        }
        colorTables.append((space, table))
        return table
    }

    private static func ycbcrMatrix(for buffer: CVPixelBuffer, format: OSType) -> simd_float4x4? {
        let fullRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let matrix = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil)
        // Wide color movies use a third matrix. Core Image draws those.
        if let matrix, !CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4), !CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2) { return nil }
        let is601 = matrix != nil && CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4)
        let kr: Float = is601 ? 0.299 : 0.2126
        let kb: Float = is601 ? 0.114 : 0.0722
        let kg: Float = 1 - kr - kb
        let sy: Float = fullRange ? 1.0 : (255.0 / 219.0)
        let sc: Float = fullRange ? 1.0 : (255.0 / 224.0)
        let oy: Float = fullRange ? 0.0 : (16.0 / 255.0)
        let oc: Float = 128.0 / 255.0

        let rCr = 2 * (1 - kr) * sc
        let gCb = -2 * kb * (1 - kb) / kg * sc
        let gCr = -2 * kr * (1 - kr) / kg * sc
        let bCb = 2 * (1 - kb) * sc

        let rOff = -sy * oy - rCr * oc
        let gOff = -sy * oy - gCb * oc - gCr * oc
        let bOff = -sy * oy - bCb * oc

        return simd_float4x4(columns: (
            SIMD4<Float>(sy, sy, sy, 0),
            SIMD4<Float>(0, gCb, bCb, 0),
            SIMD4<Float>(rCr, gCr, 0, 0),
            SIMD4<Float>(rOff, gOff, bOff, 1)
        ))
    }

    private func cvTexture(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat, width: Int, height: Int,
                           retained: inout [CVMetalTexture]) -> MTLTexture? {
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, buffer, nil, format, width, height, plane, &cvTex)
        guard status == kCVReturnSuccess, let cvTex, let mtl = CVMetalTextureGetTexture(cvTex) else { return nil }
        retained.append(cvTex)
        return mtl
    }

    private func photoTexture(_ cg: CGImage) -> MTLTexture? {
        let key = PhotoKey(cg)
        if let cached = photoTextures.object(forKey: key) { return cached }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }

        // Fast direct upload when CGImage is already 8-bit 4-channel sRGB.
        let bpp = cg.bitsPerPixel, bpc = cg.bitsPerComponent
        let order = cg.bitmapInfo.intersection(.byteOrderMask)
        let alpha = cg.alphaInfo
        let isSRGB = cg.colorSpace?.name == CGColorSpace.sRGB
        var directFormat: MTLPixelFormat?
        if isSRGB, bpp == 32, bpc == 8 {
            if order == .byteOrder32Little, alpha == .premultipliedFirst || alpha == .noneSkipFirst {
                directFormat = .bgra8Unorm
            } else if (order == .byteOrder32Big || order == []), alpha == .premultipliedLast || alpha == .noneSkipLast {
                directFormat = .rgba8Unorm
            }
        }
        if let format = directFormat, let data = cg.dataProvider?.data, let ptr = CFDataGetBytePtr(data),
           CFDataGetLength(data) >= cg.bytesPerRow * h {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            desc.usage = .shaderRead
            if let tex = device.makeTexture(descriptor: desc) {
                tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: ptr, bytesPerRow: cg.bytesPerRow)
                photoTextures.setObject(tex, forKey: key, cost: w * h * 4)
                return tex
            }
        }

        // Core Image converts other color profiles for stills and exports. Core Graphics does it
        // slightly differently, so colors would shift while a photo is being changed.
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        let bytesPerRow = w * 4
        var raw = [UInt8](repeating: 0, count: bytesPerRow * h)
        raw.withUnsafeMutableBytes { buf in
            converter.render(CIImage(cgImage: cg), toBitmap: buf.baseAddress!, rowBytes: bytesPerRow,
                             bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .BGRA8, colorSpace: HexColor.srgb)
            tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: buf.baseAddress!, bytesPerRow: bytesPerRow)
        }
        photoTextures.setObject(tex, forKey: key, cost: w * h * 4)
        return tex
    }

    private func ensureTexture(_ slot: inout MTLTexture?, width: Int, height: Int, exact: Bool,
                               format: MTLPixelFormat = .rgba16Float,
                               usage: MTLTextureUsage) -> MTLTexture? {
        let needW = exact ? width : max(2, ((width + 1 + 63) / 64) * 64)
        let needH = exact ? height : max(2, ((height + 1 + 63) / 64) * 64)
        if let tex = slot, tex.pixelFormat == format {
            if exact ? (tex.width == width && tex.height == height)
                     : (tex.width >= width + 1 && tex.height >= height + 1 && tex.width <= needW * 2 && tex.height <= needH * 2) {
                return tex
            }
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: needW, height: needH, mipmapped: false)
        desc.usage = usage
        desc.storageMode = .private
        let tex = device.makeTexture(descriptor: desc)
        slot = tex
        return tex
    }

    private func allocScratch(byteLength: Int) -> (MTLBuffer, Int)? {
        let aligned = max(256, (byteLength + 255) & ~255)
        let needed = scratchOffset + aligned
        if scratchBuf == nil || scratchBuf!.length < needed {
            let cap = max(65536, needed * 2)
            guard let next = device.makeBuffer(length: cap, options: .storageModeShared) else { return nil }
            if let old = scratchBuf, scratchOffset > 0 {
                memcpy(next.contents(), old.contents(), scratchOffset)
            }
            scratchBuf = next
        }
        guard let buf = scratchBuf else { return nil }
        let offset = scratchOffset
        scratchOffset += aligned
        return (buf, offset)
    }

    private func encodeSeamBlend(
        enc: MTLComputeCommandEncoder,
        canvas: MTLTexture,
        bound: BoundMedia,
        item: SceneItem,
        target: SceneItem,
        blend: SeamBlend,
        scale: Double,
        frameVec: SIMD4<Float>,
        mediaVec: SIMD4<Float>,
        clipVec: SIMD4<UInt32>,
        overlapPx: SIMD4<UInt32>,
        boundsVec: SIMD4<Float>
    ) -> Bool {
        let layer = item.layer
        let w = Double(frameVec.z), h = Double(frameVec.w)
        let unitX = w / layer.width, unitY = h / layer.height
        let horizontal = blend.edge.isHorizontal
        let crossUnit = horizontal ? unitX : unitY
        let crossSize = Double(horizontal ? boundsVec.z : boundsVec.w)
        let analysis = blend.analysis.flatMap { $0.matches(layer, target.layer, edge: blend.edge) ? $0 : nil }
        let soft = blend.resolvedStyle == .soft

        // Build path buffer: float2(offset, widthScale).
        let savedPath = blend.followsDetail ? (soft && analysis?.softPath.isEmpty == false ? analysis?.softPath : analysis?.path) ?? [] : []
        let widths = blend.adaptiveWidth ? analysis?.widthProfile ?? [] : []
        let pathCount = max(1, savedPath.count, widths.count)
        guard let (pBuf, pOff) = allocScratch(byteLength: pathCount * MemoryLayout<SIMD2<Float>>.stride) else { return false }
        let pPtr = pBuf.contents().advanced(by: pOff).bindMemory(to: SIMD2<Float>.self, capacity: pathCount)
        func sampleArr(_ values: [Double], _ idx: Int, _ fallback: Double) -> Float {
            guard let first = values.first else { return Float(fallback) }
            guard values.count > 1, pathCount > 1 else { return Float(first) }
            let x = Double(idx) / Double(pathCount - 1) * Double(values.count - 1)
            let i = min(values.count - 2, Int(x)), f = x - Double(i)
            return Float(values[i] * (1 - f) + values[i + 1] * f)
        }
        for i in 0..<pathCount {
            pPtr[i] = SIMD2<Float>(sampleArr(savedPath, i, 0.5), sampleArr(widths, i, 1.0))
        }

        // Build regional profile buffer: [gain, bias, shift] per region.
        let regions = max(1, analysis?.regionCount ?? 1)
        let colorMatch = analysis == nil ? 0.0 : soft ? blend.toneMatch : blend.colorMatch
        var hasPrepare = colorMatch > 0
        guard let (profBuf, profOff) = allocScratch(byteLength: regions * 3 * MemoryLayout<SIMD4<Float>>.stride) else { return false }
        let profPtr = profBuf.contents().advanced(by: profOff).bindMemory(to: SIMD4<Float>.self, capacity: regions * 3)
        let regional = (analysis?.regionCount ?? 0) > 0
        for r in 0..<regions {
            func color(_ c: Int) -> (gain: Double, bias: Double) { analysis?.color(region: r, channel: c, soft: soft) ?? (1, 0) }
            let sx = (regional ? analysis!.regionShift[r * 2] : analysis?.shiftX ?? 0) * blend.alignment + blend.offsetX
            let sy = (regional ? analysis!.regionShift[r * 2 + 1] : analysis?.shiftY ?? 0) * blend.alignment + blend.offsetY
            let shiftX = Float(sx * unitX), shiftY = Float(sy * unitY)
            if abs(shiftX) > 0.01 || abs(shiftY) > 0.01 { hasPrepare = true }
            profPtr[r] = SIMD4<Float>(Float(color(0).gain), Float(color(1).gain), Float(color(2).gain), 0)
            profPtr[regions + r] = SIMD4<Float>(Float(color(0).bias), Float(color(1).bias), Float(color(2).bias), 0)
            profPtr[2 * regions + r] = SIMD4<Float>(shiftX, shiftY, 0, 0)
        }

        let widthParam = max(1.0, min(blend.width * crossUnit, crossSize * 0.9))
        let texture = SeamTexture(blend, width: widthParam, soft: soft)

        let forward: Double = blend.edge.isReversed ? -1 : 1
        let phase = (blend.seed * 0.618034).truncatingRemainder(dividingBy: 1) * 2 * .pi
        let reach = 0.5 * (horizontal ? w : h)
        let coarsest = max(1.0, crossSize / 8.0)
        let firstSigma = coarsest / 32.0

        var params = SeamParams(
            frame: frameVec,
            media: mediaVec,
            overlapPx: overlapPx,
            bounds: boundsVec,
            size: SIMD4<Float>(Float(w), Float(h), horizontal ? 1 : 0, Float(forward)),
            seam: SIMD4<Float>(Float(blend.position), Float(pathCount), Float(texture.detail), soft ? 1 : 0),
            prepare: SIMD4<Float>(Float(regions), Float(reach), Float(colorMatch), blend.colorReach == .wholePhoto ? 0 : Float(reach)),
            bands: SIMD4<Float>(Float(firstSigma), soft ? 6 : 0, Float(texture.softness), 0),
            style: SIMD4<Float>(Float(texture.kind), Float(texture.amplitude), Float(texture.scale), Float(blend.seed)),
            unit: SIMD2<Float>(Float(unitX), Float(unitY)),
            shape: SIMD4<Float>(Float(blend.tilt * 0.9), Float(-blend.curve * forward), Float(blend.wave), Float(blend.waveCount)),
            extra: SIMD4<Float>(Float(blend.taper), Float(phase), hasPrepare ? 1 : 0, Float(widthParam)),
            clip: clipVec,
            levelScale01: SIMD4<Float>(1, 1, 1, 1),
            levelScale23: SIMD4<Float>(1, 1, 1, 1),
            levelScale45: SIMD4<Float>(1, 1, 1, 1),
            isVideo: bound.isVideo ? 1 : 0,
            ycbcrToRGB: bound.ycbcrToRGB
        )

        var levelTextures: [MTLTexture] = Array(repeating: dummyTexture, count: 6)
        var levelScales: [SIMD2<Float>] = Array(repeating: SIMD2<Float>(1, 1), count: 6)

        if soft {
            let ow = Int(overlapPx.z), oh = Int(overlapPx.w)
            guard let diff = ensureTexture(&diffTex, width: ow, height: oh, exact: false,
                                           usage: [.shaderRead, .shaderWrite]) else { return false }
            enc.setComputePipelineState(seamDifference)
            enc.setTexture(canvas, index: 0)
            enc.setTexture(bound.rgba, index: 1)
            enc.setTexture(bound.y, index: 2)
            enc.setTexture(bound.cbcr, index: 3)
            enc.setTexture(bound.colors, index: 14)
            enc.setTexture(diff, index: 4)
            enc.setBuffer(pBuf, offset: pOff, index: 0)
            enc.setBuffer(profBuf, offset: profOff, index: 1)
            enc.setBytes(&params, length: MemoryLayout<SeamParams>.stride, index: 2)
            dispatch2D(enc, pipeline: seamDifference, width: ow + 1, height: oh + 1)

            // Reuse one scratch texture for horizontal blur and one for 2x downsampling across all levels.
            guard let sharedTmp = ensureTexture(&blurTmp, width: ow, height: oh, exact: false,
                                                usage: [.shaderRead, .shaderWrite]),
                  let sharedDown = ensureTexture(&blurDown, width: max(2, (ow + 1) / 2), height: max(2, (oh + 1) / 2), exact: false,
                                                 usage: [.shaderRead, .shaderWrite]) else { return false }

            // Build 6 multi-band Gaussian blur levels progressively with 2x pyramid downsampling
            // whenever sigma exceeds 2.2 px in the current level's space.
            var curTex = diff
            var curW = ow, curH = oh
            var curSigma = 0.0
            for i in 0..<6 {
                let targetSigma = firstSigma * pow(2.0, Double(i))
                if targetSigma < 0.3 {
                    levelTextures[i] = diff
                    levelScales[i] = SIMD2<Float>(Float(ow) / Float(diff.width), Float(oh) / Float(diff.height))
                    continue
                }
                let scaleX0 = Double(curW) / Double(ow)
                if targetSigma * scaleX0 > 2.2, curW > 4, curH > 4 {
                    let nextW = max(2, (curW + 1) / 2), nextH = max(2, (curH + 1) / 2)
                    var dp = BlurParams.downsample(
                        srcSize: SIMD2(UInt32(curW), UInt32(curH)),
                        dstSize: SIMD2(UInt32(nextW), UInt32(nextH)),
                        srcScale: SIMD2(Float(curW) / Float(curTex.width), Float(curH) / Float(curTex.height))
                    )
                    enc.setComputePipelineState(downsample2x)
                    enc.setTexture(curTex, index: 0)
                    enc.setTexture(sharedDown, index: 1)
                    enc.setBytes(&dp, length: MemoryLayout<BlurParams>.stride, index: 0)
                    dispatch2D(enc, pipeline: downsample2x, width: nextW + 1, height: nextH + 1)
                    curTex = sharedDown
                    curW = nextW; curH = nextH
                }
                let ratioX = Double(curW) / Double(ow)
                let ratioY = Double(curH) / Double(oh)
                let deltaSigma = sqrt(max(0.01, targetSigma * targetSigma - curSigma * curSigma))
                let sx = max(0.3, deltaSigma * ratioX)
                let sy = max(0.3, deltaSigma * ratioY)
                let rx = min(24, max(1, Int32(ceil(sx * 2.5))))
                let ry = min(24, max(1, Int32(ceil(sy * 2.5))))

                guard let out = ensureTexture(&blurOut[i], width: curW, height: curH, exact: false,
                                              usage: [.shaderRead, .shaderWrite]) else { return false }
                var hp = BlurParams.blur1D(
                    srcSize: SIMD2(UInt32(curW), UInt32(curH)),
                    texSize: SIMD2(curTex.width, curTex.height),
                    sigma: sx, radius: rx, horizontal: true
                )
                enc.setComputePipelineState(blur1D)
                enc.setTexture(curTex, index: 0)
                enc.setTexture(sharedTmp, index: 1)
                enc.setBytes(&hp, length: MemoryLayout<BlurParams>.stride, index: 0)
                dispatch2D(enc, pipeline: blur1D, width: curW + 1, height: curH + 1, preferredWidth: 32)

                var vp = BlurParams.blur1D(
                    srcSize: SIMD2(UInt32(curW), UInt32(curH)),
                    texSize: SIMD2(sharedTmp.width, sharedTmp.height),
                    sigma: sy, radius: ry, horizontal: false
                )
                enc.setTexture(sharedTmp, index: 0)
                enc.setTexture(out, index: 1)
                enc.setBytes(&vp, length: MemoryLayout<BlurParams>.stride, index: 0)
                dispatch2D(enc, pipeline: blur1D, width: curW + 1, height: curH + 1, preferredWidth: 8)

                curTex = out
                curSigma = targetSigma
                levelTextures[i] = out
                levelScales[i] = SIMD2<Float>(Float(curW) / Float(out.width), Float(curH) / Float(out.height))
            }
            params.levelScale01 = SIMD4<Float>(levelScales[0].x, levelScales[0].y, levelScales[1].x, levelScales[1].y)
            params.levelScale23 = SIMD4<Float>(levelScales[2].x, levelScales[2].y, levelScales[3].x, levelScales[3].y)
            params.levelScale45 = SIMD4<Float>(levelScales[4].x, levelScales[4].y, levelScales[5].x, levelScales[5].y)
        }

        enc.setComputePipelineState(seamComposite)
        enc.setTexture(canvas, index: 0)
        enc.setTexture(bound.rgba, index: 1)
        enc.setTexture(bound.y, index: 2)
        enc.setTexture(bound.cbcr, index: 3)
        enc.setTexture(bound.colors, index: 14)
        for i in 0..<6 { enc.setTexture(levelTextures[i], index: 4 + i) }
        enc.setBuffer(pBuf, offset: pOff, index: 0)
        enc.setBuffer(profBuf, offset: profOff, index: 1)
        enc.setBytes(&params, length: MemoryLayout<SeamParams>.stride, index: 2)
        dispatch2D(enc, pipeline: seamComposite, width: Int(clipVec.z - clipVec.x), height: Int(clipVec.w - clipVec.y))
        return true
    }

    private func dispatch2D(_ enc: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState, width: Int, height: Int,
                            preferredWidth: Int = 16) {
        guard width > 0, height > 0 else { return }
        let tw = min(preferredWidth, pipeline.threadExecutionWidth)
        let th = max(1, min(256 / tw, pipeline.maxTotalThreadsPerThreadgroup / tw))
        enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }
}
