//
//  ParticleMetalView.swift
//  quick-test
//
//  Created by Павел Коростелев on 18.04.2026.
//

import MetalKit
import QuartzCore
import SwiftUI
import UIKit

struct ParticleSettings: Codable, Equatable {
    var density: Double = 4_200
    var brightness: Double = 1.0
    var particleSize: Double = 1.0
    var driftSpeed: Double = 1.0
    var touchForce: Double = 1.0
    var cloudRecoverySpeed: Double = 1.0

    private enum CodingKeys: String, CodingKey {
        case density
        case brightness
        case particleSize
        case driftSpeed
        case touchForce
        case cloudRecoverySpeed
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        density = try container.decodeIfPresent(Double.self, forKey: .density) ?? 4_200
        brightness = try container.decodeIfPresent(Double.self, forKey: .brightness) ?? 1.0
        particleSize = try container.decodeIfPresent(Double.self, forKey: .particleSize) ?? 1.0
        driftSpeed = try container.decodeIfPresent(Double.self, forKey: .driftSpeed) ?? 1.0
        touchForce = try container.decodeIfPresent(Double.self, forKey: .touchForce) ?? 1.0
        cloudRecoverySpeed = try container.decodeIfPresent(Double.self, forKey: .cloudRecoverySpeed) ?? 1.0
    }
}

struct ParticleMetalView: UIViewRepresentable {
    let settings: ParticleSettings

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> TouchMetalView {
        let device = MTLCreateSystemDefaultDevice()
        let view = TouchMetalView(frame: .zero, device: device)
        view.backgroundColor = .black
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = 60

        guard let device else {
            return view
        }

        let renderer = ParticleRenderer(device: device, view: view)
        renderer.apply(settings: settings, forceRebuild: true)
        context.coordinator.renderer = renderer
        view.delegate = renderer
        view.touchHandler = { [weak renderer] point, phase in
            renderer?.handleTouch(point, phase: phase)
        }
        return view
    }

    func updateUIView(_ uiView: TouchMetalView, context: Context) {
        context.coordinator.renderer?.apply(settings: settings)
    }

    final class Coordinator {
        var renderer: ParticleRenderer?
    }
}

enum ParticleTouchPhase {
    case active
    case ended
}

final class TouchMetalView: MTKView {
    var touchHandler: ((CGPoint, ParticleTouchPhase) -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        sendTouch(touches, phase: .active)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        sendTouch(touches, phase: .active)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        sendTouch(touches, phase: .ended)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        sendTouch(touches, phase: .ended)
    }

    private func sendTouch(_ touches: Set<UITouch>, phase: ParticleTouchPhase) {
        guard let point = touches.first?.location(in: self) else {
            touchHandler?(.zero, .ended)
            return
        }
        touchHandler?(point, phase)
    }
}

private struct Particle {
    var position: SIMD2<Float>
    var homePosition: SIMD2<Float>
    var velocity: SIMD2<Float>
    var depth: Float
    var size: Float
    var opacity: Float
    var seed: Float
}

private struct ParticleUniforms {
    var viewportSize: SIMD2<Float>
    var time: Float
    var deviceScale: Float
}

final class ParticleRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private var settings = ParticleSettings()
    private var particles: [Particle] = []
    private var particleBuffer: MTLBuffer?
    private var viewportSize: SIMD2<Float> = .zero
    private var lastFrameTime: CFTimeInterval = CACurrentMediaTime()
    private var touchPoint: SIMD2<Float>?
    private var touchFade: Float = 0
    private var lastTouchPoint: SIMD2<Float>?
    private var currentScale: Float

    init(device: MTLDevice, view: MTKView) {
        self.device = device
        self.commandQueue = device.makeCommandQueue()!
        self.currentScale = Float(view.contentScaleFactor)

        let library = try! device.makeLibrary(source: Self.shaderSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "particleVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "particleFragment")
        descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].rgbBlendOperation = .add
        descriptor.colorAttachments[0].alphaBlendOperation = .add
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        self.pipelineState = try! device.makeRenderPipelineState(descriptor: descriptor)

        super.init()
        rebuildParticles(for: view.drawableSize)
    }

    func apply(settings newSettings: ParticleSettings, forceRebuild: Bool = false) {
        let oldCount = particleCount(for: settings)
        let newCount = particleCount(for: newSettings)
        let sizeChanged = abs(settings.particleSize - newSettings.particleSize) > 0.001
        let brightnessChanged = abs(settings.brightness - newSettings.brightness) > 0.001
        settings = newSettings

        if forceRebuild || oldCount != newCount || sizeChanged || brightnessChanged {
            rebuildParticles(for: CGSize(width: CGFloat(viewportSize.x), height: CGFloat(viewportSize.y)))
        }
    }

    func handleTouch(_ point: CGPoint, phase: ParticleTouchPhase) {
        let metalPoint = SIMD2<Float>(Float(point.x) * currentScale, Float(point.y) * currentScale)

        switch phase {
        case .active:
            touchPoint = metalPoint
            touchFade = 1
        case .ended:
            touchFade = max(touchFade, 0.35)
            touchPoint = nil
            lastTouchPoint = nil
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        rebuildParticles(for: size)
    }

    func draw(in view: MTKView) {
        guard
            let drawable = view.currentDrawable,
            let descriptor = view.currentRenderPassDescriptor,
            !particles.isEmpty
        else {
            return
        }

        let now = CACurrentMediaTime()
        let deltaTime = min(Float(now - lastFrameTime), 1 / 24)
        lastFrameTime = now
        currentScale = Float(view.window?.screen.scale ?? view.contentScaleFactor)
        updateParticles(deltaTime: deltaTime, time: Float(now))

        let bufferLength = MemoryLayout<Particle>.stride * particles.count
        if particleBuffer == nil || particleBuffer?.length != bufferLength {
            particleBuffer = device.makeBuffer(length: bufferLength, options: .storageModeShared)
        }
        particles.withUnsafeBytes { bytes in
            particleBuffer?.contents().copyMemory(from: bytes.baseAddress!, byteCount: bufferLength)
        }

        let commandBuffer = commandQueue.makeCommandBuffer()
        let encoder = commandBuffer?.makeRenderCommandEncoder(descriptor: descriptor)
        var uniforms = ParticleUniforms(
            viewportSize: viewportSize,
            time: Float(now),
            deviceScale: currentScale
        )

        encoder?.setRenderPipelineState(pipelineState)
        encoder?.setVertexBuffer(particleBuffer, offset: 0, index: 0)
        encoder?.setVertexBytes(&uniforms, length: MemoryLayout<ParticleUniforms>.stride, index: 1)
        encoder?.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: particles.count)
        encoder?.endEncoding()

        commandBuffer?.present(drawable)
        commandBuffer?.commit()
    }

    private func rebuildParticles(for size: CGSize) {
        viewportSize = SIMD2<Float>(max(Float(size.width), 1), max(Float(size.height), 1))
        particles = (0..<particleCount(for: settings)).map { index in
            makeParticle(index: index, viewportSize: viewportSize)
        }
        particleBuffer = nil
    }

    private func makeParticle(index: Int, viewportSize: SIMD2<Float>) -> Particle {
        let seed = Float(index) * 19.733 + 7.91
        let depth = random(seed + 3.1)
        let frontness = pow(depth, 1.4)
        let position = SIMD2<Float>(
            random(seed + 1.3) * viewportSize.x,
            random(seed + 2.7) * viewportSize.y
        )
        let size = mix(0.34, 1.18, frontness) * currentScale * Float(settings.particleSize)
        let opacity = mix(0.12, 0.46, frontness) * Float(settings.brightness)
        let speed = mix(1.8, 16, frontness) * Float(settings.driftSpeed)
        let angle = random(seed + 9.4) * .pi * 2

        return Particle(
            position: position,
            homePosition: position,
            velocity: SIMD2<Float>(cos(angle), sin(angle)) * speed,
            depth: depth,
            size: size,
            opacity: opacity,
            seed: seed
        )
    }

    private func updateParticles(deltaTime: Float, time: Float) {
        let activeTouch = touchPoint ?? lastTouchPoint
        touchFade = max(0, touchFade - deltaTime * (touchPoint == nil ? 0.85 : 0.08))

        for index in particles.indices {
            var particle = particles[index]
            let depthWeight = 0.35 + particle.depth * 1.65
            let drift = SIMD2<Float>(
                sin(time * 0.35 + particle.seed) + sin(time * 0.11 + particle.seed * 1.7) * 0.6,
                cos(time * 0.31 + particle.seed * 1.2) + sin(time * 0.17 + particle.seed * 0.8) * 0.5
            ) * (0.65 + depthWeight * 1.35) * Float(settings.driftSpeed)

            particle.velocity += drift * deltaTime
            particle.velocity *= 0.982

            if let activeTouch, touchFade > 0.01 {
                let offset = particle.position - activeTouch
                let distance = max(simd_length(offset), 1)
                let direction = offset / distance
                let radius: Float = 210 * currentScale
                let influence = max(0, 1 - distance / radius)
                let impulse = pow(influence, 2) * (360 + particle.depth * 650) * touchFade * Float(settings.touchForce)
                let swirl = SIMD2<Float>(-direction.y, direction.x) * impulse * 0.33
                particle.velocity += (direction * impulse + swirl) * deltaTime
            }

            let recoveryVector = particle.homePosition - particle.position
            let recoveryDistance = simd_length(recoveryVector)
            if recoveryDistance > 0.001 {
                let recoveryDirection = recoveryVector / recoveryDistance
                let recoveryStrength = min(recoveryDistance / (220 * currentScale), 1)
                let spring = recoveryDirection * recoveryStrength * (120 + particle.depth * 180) * Float(settings.cloudRecoverySpeed)
                particle.velocity += spring * deltaTime
                particle.velocity *= 1 - min(0.045 * Float(settings.cloudRecoverySpeed) * deltaTime, 0.03)
            }

            particle.position += particle.velocity * deltaTime
            wrap(&particle.position, margin: 28 * currentScale)
            particles[index] = particle
        }

        if let touchPoint {
            lastTouchPoint = touchPoint
        }
    }

    private func wrap(_ position: inout SIMD2<Float>, margin: Float) {
        if position.x < -margin { position.x = viewportSize.x + margin }
        if position.x > viewportSize.x + margin { position.x = -margin }
        if position.y < -margin { position.y = viewportSize.y + margin }
        if position.y > viewportSize.y + margin { position.y = -margin }
    }

    private func particleCount(for settings: ParticleSettings) -> Int {
        max(200, Int(settings.density.rounded()))
    }

    private func random(_ value: Float) -> Float {
        fract(sin(value * 12.9898) * 43_758.547)
    }

    private func fract(_ value: Float) -> Float {
        value - floor(value)
    }

    private func mix(_ start: Float, _ end: Float, _ amount: Float) -> Float {
        start + (end - start) * amount
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Particle {
        float2 position;
        float2 velocity;
        float depth;
        float size;
        float opacity;
        float seed;
    };

    struct ParticleUniforms {
        float2 viewportSize;
        float time;
        float deviceScale;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
        float depth;
        float opacity;
        float seed;
    };

    vertex VertexOut particleVertex(
        uint vertexID [[vertex_id]],
        uint instanceID [[instance_id]],
        const device Particle *particles [[buffer(0)]],
        constant ParticleUniforms &uniforms [[buffer(1)]]
    ) {
        constexpr float2 corners[6] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0, -1.0),
            float2( 1.0,  1.0),
            float2(-1.0,  1.0)
        };

        Particle particle = particles[instanceID];
        float depth = clamp(particle.depth, 0.0, 1.0);
        float spriteSpread = mix(3.15, 2.15, depth);
        float radius = particle.size * spriteSpread;
        float2 corner = corners[vertexID];
        float2 pixelPosition = particle.position + corner * radius;
        float2 clip = float2(
            pixelPosition.x / uniforms.viewportSize.x * 2.0 - 1.0,
            1.0 - pixelPosition.y / uniforms.viewportSize.y * 2.0
        );

        VertexOut out;
        out.position = float4(clip, 0.0, 1.0);
        out.uv = corner;
        out.depth = depth;
        out.opacity = particle.opacity;
        out.seed = particle.seed;
        return out;
    }

    fragment half4 particleFragment(VertexOut in [[stage_in]]) {
        float d = length(in.uv);
        float depth = clamp(in.depth, 0.0, 1.0);
        float coreRadius = mix(0.20, 0.32, depth);
        float edge = fwidth(d) * 2.0;
        float core = 1.0 - smoothstep(coreRadius - edge, coreRadius + edge, d);
        float dustHalo = exp(-d * d * mix(3.8, 6.8, depth)) * 0.24;
        float sparkle = 0.88 + 0.12 * sin(in.seed + in.position.x * 0.014 + in.position.y * 0.018);
        float alpha = clamp((core * 0.9 + dustHalo) * in.opacity * sparkle, 0.0, 0.78);
        float3 white = mix(float3(0.72, 0.75, 0.82), float3(1.0, 1.0, 0.96), depth);
        return half4(half3(white * alpha), half(alpha));
    }
    """
}
