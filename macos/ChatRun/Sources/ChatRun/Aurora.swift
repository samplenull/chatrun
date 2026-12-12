#if !BASELINE_WORKSPACE
import AppKit
import Metal

/// Bake one reusable, premultiplied ribbon on a worker. No drawable queue, frame
/// timer or text readback. CA plays the short flight only when a batch lands.
enum Aurora {
    struct Flight {
        let images: [CGImage]
        let gpuMS: Double
    }

    static func bake() throws -> Flight? {
        let width = 768, height = 96, count = 24, stride = width * height * 4
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let kernel = try device.makeLibrary(source: source, options: nil).makeFunction(name: "ribbon"),
              let buffer = device.makeBuffer(length: stride * count, options: .storageModeShared),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        let pipeline = try device.makeComputePipelineState(function: kernel)
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.dispatchThreads(.init(width: width, height: height, depth: count),
                                threadsPerThreadgroup: .init(width: 16, height: 8, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted() // worker only
        guard command.status == .completed else { return nil }
        var images: [CGImage] = []
        for frame in 0..<count {
            let data = Data(bytes: buffer.contents().advanced(by: stride * frame), count: stride)
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { return nil }
            images.append(image)
        }
        return Flight(images: images, gpuMS: (command.gpuEndTime - command.gpuStartTime) * 1000)
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void ribbon(device uchar4 *pixels [[buffer(0)]],
                       uint3 id [[thread_position_in_grid]], uint3 size [[threads_per_grid]]) {
        float2 uv = (float2(id.xy) + 0.5) / float2(size.xy);
        float t = float(id.z) / float(size.z - 1);
        float x = uv.x, y = 1.0 - uv.y;
        float phase = 8.0*x - 5.0*t;
        float front = x - (1.38*t - 0.16);
        float arc = 0.20 + 0.105*sin(phase) + 0.04*sin(phase*2.6);
        float distance = abs(y - arc);
        float filament = exp(-distance*85.0) + 0.26*exp(-distance*10.0);
        float echo = exp(-abs(y - 0.19 - 0.09*cos(phase + x*4.0))*60.0);
        float envelope = smoothstep(0.0, 0.12, t) * (1.0-smoothstep(0.6, 1.0, t));
        float silk = 0.5 + 0.5*sin(x*171.0 + 3.0*sin(x*51.0) + t*4.0);
        float mist = exp(-y*4.2) * (0.27 + 0.10*silk);
        float a = (filament*0.83 + echo*0.32 + mist) * exp(-front*front*9.0);
        a = saturate(a * envelope * smoothstep(0.0, 0.06, y) * (1.0-smoothstep(0.75,1.0,y)));
        float3 tint = mix(float3(0.56,0.41,1.0), float3(0.18,1.0,0.84), smoothstep(-0.38,0.08,front));
        tint = mix(tint, float3(0.86,1.0,1.0), exp(-distance*110.0)*0.74);
        pixels[(id.z*size.y + id.y)*size.x + id.x] = uchar4(float4(tint*a,a)*255.0);
    }
    """
}
#endif
