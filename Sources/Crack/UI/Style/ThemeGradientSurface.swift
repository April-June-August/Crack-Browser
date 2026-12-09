import AppKit
import MetalKit
import SwiftUI

/// An event-driven Metal surface: no display link or continuously running render
/// loop. Only theme edits, window resizing and Space transitions submit a frame.
struct ThemeGradientSurface: NSViewRepresentable {
    let from: ThemeGradient
    var to: ThemeGradient? = nil
    var progress: Double = 0
    func makeNSView(context: Context) -> ThemeMetalView { ThemeMetalView() }
    func updateNSView(_ view: ThemeMetalView, context: Context) {
        view.set(from: from, to: to ?? from, progress: progress)
    }
}

struct ThemeGPUValues {
    var base0, base1, overlay0, overlay1: SIMD4<Float>
    var parameters, underlay, settings, coordinates: SIMD4<Float>
    init(_ gradient: ThemeGradient, aspect: Double) {
        func vector(_ color: ThemeRGBA) -> SIMD4<Float> { SIMD4(Float(color.r),Float(color.g),Float(color.b),Float(color.a)) }
        base0 = vector(gradient.base.first ?? .clear)
        base1 = vector(gradient.base.count > 1 ? gradient.base[1] : gradient.base.first ?? .clear)
        overlay0 = vector(gradient.legacyAlphas != nil && gradient.base.count > 2 ? gradient.base[2] : gradient.overlay.first ?? .clear)
        overlay1 = vector(gradient.overlay.count > 1 ? gradient.overlay[1] : gradient.overlay.first ?? .clear)
        parameters = SIMD4(Float(gradient.alpha), Float(gradient.base.count), Float(gradient.overlay.count), gradient.legacyAlphas == nil ? 0 : 1)
        underlay = vector(gradient.underlay)
        settings = SIMD4(gradient.opaque ? 1 : 0, gradient.dark ? 1 : 0, Float(gradient.legacyAlphas?.x ?? 1), Float(gradient.legacyAlphas?.y ?? 1))
        coordinates = SIMD4(Float(ThemeGradient.baseProgress(x:0,y:0,aspect:aspect)),
                            Float(ThemeGradient.baseProgress(x:1,y:0,aspect:aspect)),
                            Float(ThemeGradient.baseProgress(x:0,y:1,aspect:aspect)),
                            Float(ThemeGradient.baseProgress(x:1,y:1,aspect:aspect)))
    }
}
struct ThemeGPUUniforms {
    var from, to: ThemeGPUValues
    var transition: SIMD4<Float>
}

enum ThemeMetalRenderer {
    // Arc's renderer stores RGBA16Float and its CAMetalLayer uses extended sRGB.
    // Quantizing premultiplied colour/alpha into 8-bit UNORM here creates
    // visible contours before window composition and discards the imported
    // extended-sRGB gamut.
    static let pixelFormat = MTLPixelFormat.rgba16Float
    static let colorSpace = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    static let device = MTLCreateSystemDefaultDevice()
    static let queue = device?.makeCommandQueue()
    static let pipeline: MTLRenderPipelineState? = {
        guard let device else { return nil }
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "themeVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "themeFragment")
            descriptor.colorAttachments[0].pixelFormat = pixelFormat
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Crack theme Metal pipeline unavailable; using CPU fallback: %@", String(describing:error))
            return nil
        }
    }()

    static func encode(_ encoder: MTLRenderCommandEncoder, from: ThemeGradient, to: ThemeGradient,
                       progress: Double, aspect: Double) {
        guard let pipeline else { return }
        var uniforms = ThemeGPUUniforms(from: ThemeGPUValues(from,aspect:aspect), to: ThemeGPUValues(to,aspect:aspect),
                                       transition: SIMD4(Float(min(1,max(0,progress))),0,0,0))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ThemeGPUUniforms>.stride, index: 0)
        encoder.drawPrimitives(type:.triangleStrip, vertexStart:0, vertexCount:4)
    }

    /// NSView.cacheDisplay cannot read a CAMetalLayer's presented drawable.
    /// Use the same pipeline/uniforms in a readable texture for native drag
    /// snapshots; there is no second theme algorithm or replacement color.
    static func snapshot(from: ThemeGradient, to: ThemeGradient, progress: Double,
                         pixelSize: CGSize) -> CGImage? {
        let width = max(1, Int(pixelSize.width.rounded())), height = max(1, Int(pixelSize.height.rounded()))
        guard let device, let queue, pipeline != nil else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat,
                                                                 width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor), let command = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encode(encoder, from: from, to: to, progress: progress, aspect: Double(width) / Double(height))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        var pixels = [UInt16](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { data in
            texture.getBytes(data.baseAddress!, bytesPerRow: width * 8,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return image(pixels: pixels, width: width, height: height)
    }

    /// Drag snapshots and the CPU fallback retain the same floating-point
    /// components and colour space as the displayed Metal surface.
    static func image(pixels: [UInt16], width: Int, height: Int, shouldInterpolate: Bool = false) -> CGImage? {
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8,
                       space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
                        .union(.floatComponents).union(.byteOrder16Little),
                       provider: provider, decode: nil, shouldInterpolate: shouldInterpolate, intent: .defaultIntent)
    }

    // Independently written equivalent of gradientVertex/gradientFragment in Arc's
    // AIR. OKLab interpolation -> linear RGB source-over -> sRGB -> underlay.
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Layer { float4 c0,c1,o0,o1,p,underlay,settings,coordinates; };
    struct Uniforms { Layer a,b; float4 transition; };
    struct Vertex { float4 position [[position]]; float2 uv; };
    vertex Vertex themeVertex(uint id [[vertex_id]]) {
        float2 uv = float2(id / 2, id % 2);
        return {float4(uv.x*2-1,1-uv.y*2,0,1),uv};
    }
    float4 linearColor(float4 c) {
        float l = c.x + 0.3963377774*c.y + 0.2158037573*c.z;
        float m = c.x - 0.1055613458*c.y - 0.0638541728*c.z;
        float s = c.x - 0.0894841775*c.y - 1.291485548*c.z;
        l=l*l*l; m=m*m*m; s=s*s*s;
        return float4(4.0767416621*l-3.3077115913*m+0.2309699292*s,
                      -1.2684380046*l+2.6097574011*m-0.3413193965*s,
                      -0.0041960863*l-0.7034186147*m+1.707614701*s,c.a);
    }
    float3 srgb(float3 c) {
        float3 encoded=sign(c)*(1.055*pow(abs(c),float3(1.0/2.4))-0.055);
        return select(encoded,c*12.92,abs(c)<=0.0031308);
    }
    float4 over(float4 a,float4 b) {
        float alpha=a.a+b.a*(1-a.a);
        return alpha>0.000001 ? float4((a.rgb*a.a+b.rgb*b.a*(1-a.a))/alpha,alpha) : float4(0);
    }
    float4 layer(constant Layer &v,float2 uv) {
        if(v.p.w>0) {
            float4 c=v.p.y>2 ? (uv.y<0.5 ? mix(v.c0,v.c1,uv.y*2) : mix(v.c1,v.o0,uv.y*2-1)) : mix(v.c0,v.c1,uv.y);
            c.a=mix(v.settings.z,v.settings.w,uv.y);
            return c;
        }
        float t=mix(mix(v.coordinates.x,v.coordinates.y,uv.x),mix(v.coordinates.z,v.coordinates.w,uv.x),uv.y);
        float4 base=linearColor(v.p.y>1 ? mix(v.c0,v.c1,clamp(t*4.0/3.0,0.0,1.0)) : v.c0);
        base.a*=v.p.x;
        if(v.p.z>0) {
            float4 overlay=linearColor(v.p.z>1 ? mix(v.o0,v.o1,uv.y) : v.o0);
            overlay.a*=v.p.x;
            base=over(overlay,base);
        }
        base.rgb=srgb(base.rgb);
        base=over(base,v.underlay);
        if(v.settings.x>0) base=over(base,v.settings.y>0 ? float4(0.12,0.12,0.14,1) : float4(0.92,0.92,0.92,1));
        return base;
    }
    fragment float4 themeFragment(Vertex v [[stage_in]],constant Uniforms &u [[buffer(0)]]) {
        float4 c=mix(layer(u.a,v.uv),layer(u.b,v.uv),u.transition.x);
        return float4(c.rgb*c.a,c.a);
    }
    """
}

final class ThemeMetalView: MTKView, MTKViewDelegate {
    private var from: ThemeGradient?
    private var to: ThemeGradient?
    private var progress: Double = 0
    private let fallback = CALayer()
    private var fallbackImage: CGImage?
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    init() {
        super.init(frame:.zero,device:ThemeMetalRenderer.device)
        colorPixelFormat = ThemeMetalRenderer.pixelFormat
        colorspace = ThemeMetalRenderer.colorSpace
        clearColor = MTLClearColorMake(0,0,0,0)
        framebufferOnly = true
        isPaused = true; enableSetNeedsDisplay = true
        layer?.isOpaque = false
        delegate = self
        if ThemeMetalRenderer.pipeline == nil { layer?.addSublayer(fallback) }
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func set(from: ThemeGradient, to: ThemeGradient, progress: Double) {
        guard self.from != from || self.to != to || self.progress != progress else { return }
        self.from=from; self.to=to; self.progress=progress; needsDisplay=true
        if ThemeMetalRenderer.pipeline == nil { renderFallback() }
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        needsDisplay=true
        if ThemeMetalRenderer.pipeline == nil { renderFallback() }
    }
    func draw(in view: MTKView) {
        guard let from, let to, ThemeMetalRenderer.pipeline != nil,
              let drawable=currentDrawable, let pass=currentRenderPassDescriptor,
              let command=ThemeMetalRenderer.queue?.makeCommandBuffer(), let encoder=command.makeRenderCommandEncoder(descriptor:pass) else { return }
        ThemeMetalRenderer.encode(encoder,from:from,to:to,progress:progress,aspect:Double(drawableSize.width/max(1,drawableSize.height)))
        encoder.endEncoding(); command.present(drawable); command.commit()
    }

    /// Read the current theme without inserting another native view into the
    /// hosted SwiftUI layer order or sampling a hidden drag source's window.
    func nativeSnapshotImage() -> CGImage? {
        guard let from, let to, !bounds.isEmpty else { return nil }
        let scale = window?.backingScaleFactor ?? 1
        let pixelSize = drawableSize.width > 0 && drawableSize.height > 0
            ? drawableSize : CGSize(width: bounds.width * scale, height: bounds.height * scale)
        return ThemeMetalRenderer.snapshot(from: from, to: to, progress: progress, pixelSize: pixelSize)
            ?? fallbackImage
    }
    private func renderFallback() {
        guard let from, let to else { return }
        let size=96, aspect=Double(bounds.width/max(1,bounds.height))
        var pixels=[UInt16](repeating:0,count:size*size*4)
        for y in 0..<size { for x in 0..<size {
            let a=from.sample(x:Double(x)/95,y:Double(y)/95,aspect:aspect)
            let b=to.sample(x:Double(x)/95,y:Double(y)/95,aspect:aspect)
            let c=a.mix(b,progress), i=(y*size+x)*4
            for (j,v) in [c.r*c.a,c.g*c.a,c.b*c.a,c.a].enumerated() { pixels[i+j]=Float16(v).bitPattern }
        } }
        guard let image=ThemeMetalRenderer.image(pixels:pixels,width:size,height:size,shouldInterpolate:true) else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fallbackImage=image
        fallback.frame=bounds; fallback.contents=image; CATransaction.commit()
    }
}
