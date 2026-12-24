const std = @import("std");

const math = @import("math.zig");
const prim = @import("geometry_primitives.zig");
const geom = @import("geometry.zig");
const samp = @import("sampling.zig");
const rand = @import("random.zig");

const Vec3 = math.Vec3;
const mul = math.mul;
const add = math.add;
const sub = math.sub;
const dot = math.dot;
const div = math.div;
const normalize = math.normalize;

pub const Renderers = enum {
    depth,
    direct,
    indirect,
};

const bump = 1.0e-5;
const zero: Vec3 = @splat(0.0);
const miss: geom.IntersectResult = .{ .emit = @splat(0.0) };

pub fn renderDepth(camera_ray: prim.Ray, scene: geom.Scene) Vec3 {
    const far = geom.IntersectResult{ .geom = .{ .t = std.math.floatMax(f32) } };
    const d: f32 = (geom.intersectScene(camera_ray, scene) orelse far).geom.t;
    return @splat(1.0 / (d + 1.0));
}

fn computeBRDF(wi: Vec3, wr: Vec3, surf: geom.IntersectResult) Vec3 {
    const n: Vec3 = surf.geom.norm;
    return switch (surf.mtrl) {
        geom.Material.diffuse => mul(surf.refl, 1.0 / std.math.pi),
        geom.Material.specular => specular_brdf: {
            const expected_refl: Vec3 = prim.reflect(wi, n);
            if (@abs(1.0 - dot(expected_refl, wr)) < 16.0 * math.eps) {
                break :specular_brdf mul(surf.refl, math.sdiv(1.0, dot(wi, n)));
            } else {
                break :specular_brdf @splat(0.0);
            }
        },
        geom.Material.rough => torrance_sparrow_brdf: {
            const l0, const l1, const l2 = samp.buildCoordinateAxes(n);
            const lwi: Vec3 = .{ dot(wi, l0), dot(wi, l1), dot(wi, l2) };
            const lwr: Vec3 = .{ dot(wr, l0), dot(wr, l1), dot(wr, l2) };
            const sum: Vec3 = lwi + lwr;
            const lwm: Vec3 = div(sum, math.mag(sum));
            break :torrance_sparrow_brdf div(
                mul(mul(samp.D(lwm, surf.alph), surf.refl), samp.G(lwi, lwr, surf.alph)),
                (4.0 * lwi[2] * lwr[2]),
            );
        },
    };
}

fn findEmittance(path: prim.Ray, surf: geom.IntersectResult, scene: geom.Scene) ?Vec3 {
    if (dot(path.d, surf.geom.norm) <= 0.0) return null;
    return (geom.intersectScene(path, scene) orelse miss).emit;
}

fn sampleBRDF(wr: Vec3, surf: geom.IntersectResult, rng: *rand.PCGHash) ?Vec3 {
    return switch (surf.mtrl) {
        geom.Material.diffuse => samp.sampleLambertianBRDF(surf.geom.norm, rng),
        geom.Material.specular => samp.sampleSpecularBRDF(surf.geom.norm, wr),
        geom.Material.rough => samp.sampleTorranceSparrowBRDF(surf.geom.norm, wr, surf.alph, rng) orelse
            return null,
    };
}

fn probBRDF(d: Vec3, wr: Vec3, surf: geom.IntersectResult) f32 {
    return switch (surf.mtrl) {
        geom.Material.diffuse => samp.probLambertianBRDF(d, surf.geom.norm),
        geom.Material.specular => samp.probSpecularBRDF(d, surf.geom.norm, wr),
        geom.Material.rough => samp.probTorranceSparrowBRDF(d, surf.geom.norm, wr, surf.alph),
    };
}

fn reflectanceIntegrand(wi: Vec3, wr: Vec3, li: Vec3, surf: geom.IntersectResult) Vec3 {
    const brdf: Vec3 = computeBRDF(wi, wr, surf);
    const coth: f32 = dot(wi, surf.geom.norm);
    return brdf * mul(li, coth);
}

pub fn renderDirectLighting(
    camera_ray: prim.Ray,
    scene: geom.Scene,
    num_samples: usize,
    rng: *rand.PCGHash,
) Vec3 {
    const surf: geom.IntersectResult =
        geom.intersectScene(camera_ray, scene) orelse return @splat(0.0);

    const norm: Vec3 = surf.geom.norm;
    const orig: Vec3 = add(add(camera_ray.o, mul(camera_ray.d, surf.geom.t)), mul(norm, bump));

    var sum: Vec3 = @splat(0.0);
    for (0..num_samples) |_| {
        const wr: Vec3 = mul(-1.0, camera_ray.d);
        const sample = if (surf.mtrl == geom.Material.specular)
            samp.sampleSpecularBRDF(surf.geom.norm, wr)
        else
            samp.sampleLights(orig, scene, rng);
        const emit = findEmittance(.{ .o = orig, .d = sample }, surf, scene) orelse continue;
        const p = if (surf.mtrl == geom.Material.specular)
            samp.probSpecularBRDF(sample, surf.geom.norm, wr)
        else
            samp.probLights(sample, orig, scene);
        const estimate: Vec3 = div(reflectanceIntegrand(sample, wr, emit, surf), p);
        sum = add(sum, estimate);
    }

    return add(div(sum, @as(f32, @floatFromInt(num_samples))), surf.emit);
}

pub fn render(
    camera_ray: prim.Ray,
    scene: geom.Scene,
    num_samples: usize,
    rng: *rand.PCGHash,
) Vec3 {
    const BounceNode = struct {
        oppi: prim.Ray = .{},
        oppr: prim.Ray = .{},
        surf: geom.IntersectResult = .{},
    };

    const max_bounces: usize = 1 << 3;
    var bounce_stack: [max_bounces]BounceNode = undefined;
    var stack_i: usize = undefined;

    var sample_i: usize = 0;
    var pixel_color: Vec3 = .{ 0.0, 0.0, 0.0 };
    sample_loop: while (sample_i < num_samples) : (sample_i += 1) {
        stack_i = 0;

        // build bounce stack

        var oppr: prim.Ray = .{ .o = camera_ray.o, .d = camera_ray.d };
        bounce_loop: while (stack_i < max_bounces) : (stack_i += 1) {
            if (geom.intersectScene(oppr, scene)) |intersect| {
                const oppi = prim.Ray{
                    .o = add(add(oppr.o, mul(oppr.d, intersect.geom.t)), mul(intersect.geom.norm, bump)),
                    .d = sampleBRDF(mul(oppr.d, -1.0), intersect, rng) orelse break :bounce_loop,
                };
                bounce_stack[stack_i] = BounceNode{
                    .oppi = oppi,
                    .oppr = oppr,
                    .surf = intersect,
                };
                oppr = oppi;
            } else {
                if (stack_i == 0) {
                    break :sample_loop;
                } else {
                    break :bounce_loop;
                }
            }
        }

        // accumulate incoming color by unwinding bounce stack

        var incoming: Vec3 = .{ 0.0, 0.0, 0.0 }; // start black
        while (stack_i > 0) {
            stack_i -= 1;

            const node: BounceNode = bounce_stack[stack_i];
            const wr: Vec3 = mul(node.oppr.d, -1.0);

            if (node.surf.mtrl == geom.Material.specular) {
                const f: Vec3 = reflectanceIntegrand(node.oppi.d, wr, incoming, node.surf);
                const p: f32 = samp.probSpecularBRDF(node.oppi.d, node.surf.geom.norm, wr);
                incoming = div(f, p);
            } else {
                const estimate_indirect: Vec3 = blk: {
                    const f: Vec3 = reflectanceIntegrand(node.oppi.d, wr, incoming, node.surf);
                    const pi: f32 = probBRDF(node.oppi.d, wr, node.surf);
                    const pd: f32 = samp.probLights(node.oppi.d, node.oppi.o, scene);
                    const w: f32 = math.sdiv(pi * pi, (pi * pi + pd * pd));
                    break :blk mul(w, div(f, pi));
                };
                const estimate_direct: Vec3 = blk: {
                    const sample = samp.sampleLights(node.oppi.o, scene, rng);
                    const emit = findEmittance(.{ .o = node.oppi.o, .d = sample }, node.surf, scene) orelse break :blk zero;
                    const f: Vec3 = reflectanceIntegrand(sample, wr, emit, node.surf);
                    const pd = samp.probLights(sample, node.oppi.o, scene);
                    const pi = probBRDF(sample, wr, node.surf);
                    const w: f32 = math.sdiv(pd * pd, (pi * pi + pd * pd));
                    break :blk mul(w, div(f, pd));
                };
                incoming = add(estimate_direct, estimate_indirect);
            }

            incoming += node.surf.emit;
        }

        // average sample color into pixel color

        pixel_color = add(
            pixel_color,
            mul(incoming, 1.0 / @as(f32, @floatFromInt(num_samples))),
        );
    }

    return pixel_color;
}
